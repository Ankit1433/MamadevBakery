create table bakery_private.shop_supplier_payment_entries (
  id uuid primary key,
  purchase_id uuid not null references public.inventory_purchases,
  occurred_on date not null,
  amount bigint not null check (amount <> 0 and abs(amount) <= 1000000000000),
  reference text not null check (length(reference) between 1 and 120),
  reverses_id uuid unique references bakery_private.shop_supplier_payment_entries,
  recorded_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  check ((amount < 0) = (reverses_id is not null))
);
create index shop_supplier_payment_purchase_idx on bakery_private.shop_supplier_payment_entries(purchase_id);

create table bakery_private.shop_credit_accounts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique references auth.users on delete set null,
  credit_limit bigint not null check (credit_limit between 0 and 1000000000),
  approved_by uuid references auth.users on delete set null,
  approved_at timestamptz not null default now()
);

create table bakery_private.shop_credit_entries (
  id uuid primary key,
  account_id uuid not null references bakery_private.shop_credit_accounts,
  occurred_on date not null,
  amount bigint not null check (amount <> 0 and abs(amount) <= 1000000000),
  reference text not null check (length(reference) between 1 and 120),
  recorded_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now()
);
create unique index shop_credit_reference_idx on bakery_private.shop_credit_entries(account_id, lower(reference));
create index shop_credit_entries_day_idx on bakery_private.shop_credit_entries(occurred_on);

create table bakery_private.shop_expense_entries (
  id uuid primary key,
  occurred_on date not null,
  amount bigint not null check (amount <> 0 and abs(amount) <= 1000000000),
  category text not null check (category in ('rent', 'utilities', 'payroll', 'supplies', 'other')),
  reference text not null check (length(reference) between 1 and 120),
  reverses_id uuid unique references bakery_private.shop_expense_entries,
  recorded_by uuid references auth.users on delete set null,
  created_at timestamptz not null default now(),
  check ((amount < 0) = (reverses_id is not null))
);
create index shop_expense_entries_day_idx on bakery_private.shop_expense_entries(occurred_on);

alter table bakery_private.shop_supplier_payment_entries enable row level security;
alter table bakery_private.shop_credit_accounts enable row level security;
alter table bakery_private.shop_credit_entries enable row level security;
alter table bakery_private.shop_expense_entries enable row level security;
revoke all on bakery_private.shop_supplier_payment_entries, bakery_private.shop_credit_accounts,
  bakery_private.shop_credit_entries, bakery_private.shop_expense_entries from public, anon, authenticated, service_role;

create function bakery_private.validate_shop_ledger_entry(p_id uuid, p_day date, p_reference text)
returns void language plpgsql set search_path = '' as $$
begin
  if p_id is null or p_day is null or not isfinite(p_day) or p_day < date '2000-01-01'
      or p_day > (now() at time zone 'Asia/Kolkata')::date
      or length(trim(coalesce(p_reference, ''))) not between 1 and 120 then
    raise exception 'Enter a valid transaction date and reference.' using errcode = '22023';
  end if;
end;
$$;

create function public.record_shop_supplier_payment(
  p_id uuid, p_purchase_id uuid, p_day date, p_amount bigint, p_reference text, p_reverses uuid default null
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reference text := trim(coalesce(p_reference, ''));
  v_invoice public.inventory_purchases;
  v_existing bakery_private.shop_supplier_payment_entries;
  v_original bakery_private.shop_supplier_payment_entries;
  v_paid bigint;
begin
  perform bakery_private.validate_shop_ledger_entry(p_id, p_day, v_reference);
  if p_amount is null or p_amount not between 1 and 1000000000000 then
    raise exception 'Enter a positive payment amount.' using errcode = '22023';
  end if;
  select * into v_invoice from public.inventory_purchases where id = p_purchase_id for update;
  if not found or p_day < v_invoice.purchased_on then
    raise exception 'Choose an invoice and a date on or after purchase.' using errcode = '22023';
  end if;
  select * into v_existing from bakery_private.shop_supplier_payment_entries where id = p_id;
  if found then
    if (v_existing.purchase_id, v_existing.occurred_on, abs(v_existing.amount), v_existing.reference, v_existing.reverses_id)
        is distinct from (p_purchase_id, p_day, p_amount, v_reference, p_reverses) then
      raise exception 'Supplier payment retry does not match the ledger.' using errcode = '22023';
    end if;
    return p_id;
  end if;
  if p_reverses is not null then
    select * into v_original from bakery_private.shop_supplier_payment_entries
    where id = p_reverses and purchase_id = p_purchase_id and amount > 0;
    if not found or p_amount <> v_original.amount or p_day < v_original.occurred_on then
      raise exception 'Give the full original payment amount and a valid reversal date.' using errcode = '22023';
    end if;
  else
    select coalesce(sum(amount), 0) into v_paid
    from bakery_private.shop_supplier_payment_entries where purchase_id = p_purchase_id;
    if p_amount > v_invoice.total - v_paid then
      raise exception 'Payment exceeds the balance of the supplier invoice.' using errcode = '22023';
    end if;
  end if;
  insert into bakery_private.shop_supplier_payment_entries
    (id, purchase_id, occurred_on, amount, reference, reverses_id, recorded_by)
  values (p_id, p_purchase_id, p_day, case when p_reverses is null then p_amount else -p_amount end,
    v_reference, p_reverses, v_actor);
  perform bakery_private.audit('supplier.payment_recorded', p_id, jsonb_build_object('purchase_id', p_purchase_id));
  return p_id;
end;
$$;

create function public.approve_shop_credit(p_email text, p_limit bigint)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_user uuid;
  v_account uuid;
  v_balance bigint;
begin
  if p_limit is null or p_limit not between 0 and 1000000000
      or length(trim(coalesce(p_email, ''))) not between 3 and 254 then
    raise exception 'Enter a customer email and valid credit limit.' using errcode = '22023';
  end if;
  select u.id into v_user
  from auth.users u join public.customers c on c.user_id = u.id
  where lower(u.email) = lower(trim(p_email));
  if v_user is null or exists (select 1 from public.roles where user_id = v_user and role = 'admin') then
    raise exception 'Use an existing customer account.' using errcode = '22023';
  end if;
  insert into bakery_private.shop_credit_accounts(user_id, credit_limit, approved_by)
  values (v_user, 0, v_actor) on conflict (user_id) do nothing;
  select id into v_account from bakery_private.shop_credit_accounts where user_id = v_user for update;
  select coalesce(sum(amount), 0) into v_balance from bakery_private.shop_credit_entries where account_id = v_account;
  if p_limit <> 0 and p_limit < v_balance then
    raise exception 'The new credit limit is below the outstanding balance. Use zero to pause new charges.' using errcode = '22023';
  end if;
  update bakery_private.shop_credit_accounts set credit_limit = p_limit, approved_by = v_actor, approved_at = now()
  where id = v_account;
  perform bakery_private.audit('credit.limit_approved', v_account, jsonb_build_object('credit_limit',p_limit));
  return v_account;
end;
$$;

create function public.record_shop_credit_entry(
  p_id uuid, p_account_id uuid, p_day date, p_amount bigint, p_reference text
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reference text := trim(coalesce(p_reference, ''));
  v_account bakery_private.shop_credit_accounts;
  v_existing bakery_private.shop_credit_entries;
  v_balance bigint;
begin
  perform bakery_private.validate_shop_ledger_entry(p_id, p_day, v_reference);
  if p_amount is null or p_amount not between -1000000000 and 1000000000 or p_amount = 0 then
    raise exception 'Enter a valid Udhar transaction amount.' using errcode = '22023';
  end if;
  select * into v_account from bakery_private.shop_credit_accounts where id = p_account_id for update;
  if not found then raise exception 'Choose an approved account.' using errcode = '22023'; end if;
  select * into v_existing from bakery_private.shop_credit_entries where id = p_id;
  if found then
    if (v_existing.account_id, v_existing.occurred_on, v_existing.amount, v_existing.reference)
        is distinct from (p_account_id, p_day, p_amount, v_reference) then
      raise exception 'Udhar retry does not match the saved transaction.' using errcode = '22023';
    end if;
    return p_id;
  end if;
  select coalesce(sum(amount), 0) into v_balance
  from bakery_private.shop_credit_entries where account_id = p_account_id;
  if (p_amount > 0 and (v_account.user_id is null or v_account.credit_limit = 0 or
      v_balance + p_amount > v_account.credit_limit)) or v_balance + p_amount < 0 then
    raise exception 'Transaction exceeds approved credit or the outstanding balance.' using errcode = '22023';
  end if;
  insert into bakery_private.shop_credit_entries(id, account_id, occurred_on, amount, reference, recorded_by)
  values (p_id, p_account_id, p_day, p_amount, v_reference, v_actor);
  perform bakery_private.audit('credit.entry_recorded', p_id, jsonb_build_object('account_id', p_account_id));
  return p_id;
end;
$$;

create function public.record_shop_expense(
  p_id uuid, p_day date, p_category text, p_amount bigint, p_reference text, p_reverses uuid default null
)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_admin();
  v_reference text := trim(coalesce(p_reference, ''));
  v_existing bakery_private.shop_expense_entries;
  v_original bakery_private.shop_expense_entries;
begin
  perform bakery_private.validate_shop_ledger_entry(p_id, p_day, v_reference);
  if p_amount is null or p_amount not between 1 and 1000000000 or p_category is null
      or p_category not in ('rent', 'utilities', 'payroll', 'supplies', 'other') then
    raise exception 'Enter a valid expense amount and category.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery:shop-expense:' || p_id, 0));
  select * into v_existing from bakery_private.shop_expense_entries where id = p_id;
  if found then
    if (v_existing.occurred_on, v_existing.category, abs(v_existing.amount), v_existing.reference, v_existing.reverses_id)
        is distinct from (p_day, p_category, p_amount, v_reference, p_reverses) then
      raise exception 'Expense retry does not match the saved entry.' using errcode = '22023';
    end if;
    return p_id;
  end if;
  if p_reverses is not null then
    select * into v_original from bakery_private.shop_expense_entries
    where id = p_reverses and category = p_category and amount = p_amount;
    if not found or p_day < v_original.occurred_on then
      raise exception 'Reverse a matching expense on or after its recorded date.' using errcode = '22023';
    end if;
  end if;
  insert into bakery_private.shop_expense_entries(id, occurred_on, amount, category, reference, reverses_id, recorded_by)
  values (p_id, p_day, case when p_reverses is null then p_amount else -p_amount end,
    p_category, v_reference, p_reverses, v_actor);
  perform bakery_private.audit('expense.entry_recorded', p_id);
  return p_id;
end;
$$;

create function public.shop_financial_snapshot()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  perform bakery_private.require_admin();
  return jsonb_build_object(
    'payables', coalesce((
      select jsonb_agg(to_jsonb(invoice) order by invoice.purchased_on desc, invoice.id)
      from (
        select p.id, s.name as supplier, p.invoice_number, p.purchased_on, p.total,
          balance.paid, p.total - balance.paid as due
        from public.inventory_purchases p
        join public.suppliers s on s.id = p.supplier_id
        cross join lateral (
          select coalesce(sum(amount), 0) as paid from bakery_private.shop_supplier_payment_entries where purchase_id = p.id
        ) balance
        order by (p.total = balance.paid), p.purchased_on desc, p.created_at desc, p.id limit 100
      ) invoice
    ), '[]'::jsonb),
    'supplier_payments', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.created_at desc, p.id)
      from (select e.id, e.purchase_id, e.occurred_on, e.amount, e.reference, e.created_at, i.invoice_number,
                   exists (select 1 from bakery_private.shop_supplier_payment_entries where reverses_id = e.id) as reversed
            from bakery_private.shop_supplier_payment_entries e join public.inventory_purchases i on i.id = e.purchase_id
            order by e.created_at desc, e.id limit 100) p
    ), '[]'::jsonb),
    'credit_accounts', coalesce((
      select jsonb_agg(to_jsonb(a) order by a.approved_at desc, a.id)
      from (
        select c.id, coalesce(nullif(p.name, ''), u.email, 'Removed customer') as customer,
          c.credit_limit, c.user_id is not null as active, c.approved_at,
          (select coalesce(sum(amount), 0) from bakery_private.shop_credit_entries where account_id = c.id) as balance
        from bakery_private.shop_credit_accounts c left join public.profiles p on p.id = c.user_id
        left join auth.users u on u.id = c.user_id
        order by c.approved_at desc, c.id limit 100
      ) a
    ), '[]'::jsonb),
    'credit_entries', coalesce((
      select jsonb_agg(to_jsonb(c) order by c.created_at desc, c.id)
      from (
        select e.id, e.account_id, e.occurred_on, e.amount, e.reference, e.created_at,
          coalesce(nullif(p.name, ''), u.email, 'Removed customer') as customer
        from bakery_private.shop_credit_entries e join bakery_private.shop_credit_accounts a on a.id = e.account_id
        left join public.profiles p on p.id = a.user_id left join auth.users u on u.id = a.user_id
        order by e.created_at desc, e.id limit 100
      ) c
    ), '[]'::jsonb),
    'expenses', coalesce((
      select jsonb_agg(to_jsonb(e) order by e.created_at desc, e.id)
      from (select x.id, x.occurred_on, x.amount, x.category, x.reference, x.created_at,
              exists (select 1 from bakery_private.shop_expense_entries where reverses_id = x.id) as reversed
            from bakery_private.shop_expense_entries x order by created_at desc, id limit 100) e
    ), '[]'::jsonb)
  );
end;
$$;

revoke execute on function bakery_private.validate_shop_ledger_entry(uuid,date,text),
  public.record_shop_supplier_payment(uuid,uuid,date,bigint,text,uuid),
  public.approve_shop_credit(text,bigint), public.record_shop_credit_entry(uuid,uuid,date,bigint,text),
  public.record_shop_expense(uuid,date,text,bigint,text,uuid), public.shop_financial_snapshot()
  from public, anon, authenticated, service_role;
grant execute on function public.record_shop_supplier_payment(uuid,uuid,date,bigint,text,uuid),
  public.approve_shop_credit(text,bigint), public.record_shop_credit_entry(uuid,uuid,date,bigint,text),
  public.record_shop_expense(uuid,date,text,bigint,text,uuid), public.shop_financial_snapshot()
  to authenticated;
