create table bakery_private.counter_invoice_template (
  singleton boolean primary key default true check (singleton),
  layout text not null check (layout in ('simple', 'itemized')),
  seller text not null check (length(seller) between 1 and 120),
  address text not null check (length(address) <= 400),
  gstin text not null check (gstin = '' or gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][A-Z0-9]Z[A-Z0-9]$'),
  footer text not null check (length(footer) <= 300)
);
create table bakery_private.retail_product_tax (
  product_id uuid primary key references public.products,
  hsn text not null check (hsn ~ '^([0-9]{4}|[0-9]{6}|[0-9]{8})$'),
  rate_bps int not null check (rate_bps between 0 and 4000)
);
create table bakery_private.counter_invoices (
  order_id uuid primary key references public.orders,
  details jsonb not null check (jsonb_typeof(details) = 'object'),
  created_at timestamptz not null default now()
);
alter table bakery_private.counter_invoice_template enable row level security;
alter table bakery_private.retail_product_tax enable row level security;
alter table bakery_private.counter_invoices enable row level security;
revoke all on bakery_private.counter_invoice_template, bakery_private.retail_product_tax,
  bakery_private.counter_invoices from public, anon, authenticated, service_role;

create function public.counter_invoice_options()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'template', (select to_jsonb(t) - 'singleton' from bakery_private.counter_invoice_template t),
    'products', coalesce((select jsonb_agg(to_jsonb(t) order by product_id)
      from bakery_private.retail_product_tax t), '[]'::jsonb)
  );
end;
$$;

create function public.save_counter_invoice_template(
  p_layout text, p_seller text, p_address text, p_gstin text, p_footer text
)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  insert into bakery_private.counter_invoice_template(singleton, layout, seller, address, gstin, footer)
  values (true, p_layout, trim(p_seller), trim(coalesce(p_address, '')),
    upper(trim(coalesce(p_gstin, ''))), trim(coalesce(p_footer, '')))
  on conflict (singleton) do update set layout = excluded.layout, seller = excluded.seller,
    address = excluded.address, gstin = excluded.gstin, footer = excluded.footer;
  perform bakery_private.audit('counter.invoice_template_saved', null);
end;
$$;

create function public.save_retail_product_tax(p_product_id uuid, p_hsn text, p_rate_bps int)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  if not bakery_private.flag('retail_counter') then
    raise exception 'Retail counter operations are disabled.' using errcode = '42501';
  end if;
  if coalesce(trim(p_hsn), '') = '' and p_rate_bps is null then
    delete from bakery_private.retail_product_tax where product_id = p_product_id;
  else
    insert into bakery_private.retail_product_tax(product_id, hsn, rate_bps)
    values (p_product_id, trim(p_hsn), p_rate_bps)
    on conflict (product_id) do update set hsn = excluded.hsn, rate_bps = excluded.rate_bps;
  end if;
  perform bakery_private.audit('counter.product_tax_saved', p_product_id);
end;
$$;

create function bakery_private.snapshot_counter_invoice()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  sale public.orders;
  template bakery_private.counter_invoice_template;
  lines jsonb;
begin
  if not bakery_private.flag('retail_counter') then return new; end if;
  select * into sale from public.orders where id = new.order_id and fulfillment = 'counter';
  if not found then return new; end if;
  select * into template from bakery_private.counter_invoice_template where singleton;
  if not found then return new; end if;
  select jsonb_agg(jsonb_build_object('product_id', i.product_id, 'name', i.name,
    'quantity', i.quantity, 'unit_price', i.unit_price, 'amount', i.quantity::bigint * i.unit_price,
    'hsn', taxes.hsn, 'rate_bps', taxes.rate_bps,
    'estimated_gst', case when taxes.rate_bps is not null then
      round(i.quantity::numeric * i.unit_price * taxes.rate_bps / (10000 + taxes.rate_bps))::bigint end
  ) order by i.product_id) into lines
  from public.order_items i left join bakery_private.retail_product_tax taxes on taxes.product_id = i.product_id
  where i.order_id = sale.id;
  insert into bakery_private.counter_invoices(order_id, details)
  values (sale.id, jsonb_build_object('order_id', sale.id, 'created_at', sale.created_at,
    'total', sale.total, 'template', to_jsonb(template) - 'singleton', 'lines', lines,
    'gst_estimate_applied_to_total', false));
  return new;
end;
$$;
create trigger record_counter_invoice after insert on public.payments
for each row when (new.provider = 'manual') execute function bakery_private.snapshot_counter_invoice();

create function public.get_counter_invoice(p_order uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return (select details || jsonb_build_object('tender',
    coalesce(t.method, s.payment), 'paid_without_cash', coalesce(t.paid_without_cash, 0))
    from bakery_private.counter_invoices i join public.orders s on s.id = i.order_id
    left join bakery_private.counter_retail_tenders t on t.order_id = i.order_id
    where i.order_id = p_order);
end;
$$;
revoke all on function public.counter_invoice_options(), public.save_counter_invoice_template(text,text,text,text,text),
  public.save_retail_product_tax(uuid,text,int), bakery_private.snapshot_counter_invoice(),
  public.get_counter_invoice(uuid) from public, anon, authenticated, service_role;
grant execute on function public.counter_invoice_options(), public.save_counter_invoice_template(text,text,text,text,text),
  public.save_retail_product_tax(uuid,text,int), public.get_counter_invoice(uuid) to authenticated;
