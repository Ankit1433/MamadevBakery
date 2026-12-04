-- Thresholds start unconfigured. An owner chooses store policy before approvals apply.
create table bakery_private.staff_approval_thresholds (
  kind text primary key check (kind in ('refund', 'stock', 'credit_limit', 'discount', 'discount_percent')),
  threshold bigint not null check (threshold >= 0)
);

create table bakery_private.staff_approval_requests (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('refund', 'stock', 'credit_limit', 'discount', 'discount_percent')),
  payload jsonb not null,
  reason text not null,
  requester uuid not null references auth.users on delete restrict,
  requested_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '24 hours'),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'used')),
  decided_by uuid references auth.users on delete restrict,
  decided_at timestamptz,
  used_at timestamptz
);
create index staff_approval_actor_status_idx
  on bakery_private.staff_approval_requests(requester, status, expires_at);

alter table bakery_private.staff_approval_thresholds enable row level security;
alter table bakery_private.staff_approval_requests enable row level security;
revoke all on bakery_private.staff_approval_thresholds, bakery_private.staff_approval_requests
  from public, anon, authenticated, service_role;

create function bakery_private.staff_approval_capability(p_kind text)
returns text language sql immutable set search_path = '' as $$
  select case p_kind
    when 'refund' then 'returns'
    when 'stock' then 'inventory'
    when 'credit_limit' then 'accounting'
    when 'discount' then 'settings'
    when 'discount_percent' then 'settings'
  end;
$$;

create function public.save_staff_approval_threshold(p_kind text, p_threshold bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform bakery_private.require_staff('approvals');
  if bakery_private.staff_approval_capability(p_kind) is null
    or (p_threshold is not null and (
      p_threshold < 0 or p_threshold > case p_kind
        when 'stock' then 1000000 when 'discount_percent' then 10 else 1000000000 end
    )) then
    raise exception 'Enter a valid threshold or leave it empty.' using errcode = '22023';
  end if;
  if p_threshold is null then
    delete from bakery_private.staff_approval_thresholds where kind = p_kind;
  else
    insert into bakery_private.staff_approval_thresholds(kind, threshold)
      values (p_kind, p_threshold)
    on conflict (kind) do update set threshold = excluded.threshold;
  end if;
  perform bakery_private.audit('staff.approval_threshold_saved', null,
    jsonb_build_object('kind', p_kind, 'threshold', p_threshold));
end;
$$;

create function public.get_staff_approvals()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_owner boolean := public.staff_can('approvals');
begin
  if v_actor is null or bakery_private.effective_staff_role(v_actor) is null then
    raise exception 'Staff access is required.' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'can_review', v_owner,
    'thresholds', coalesce((
      select jsonb_object_agg(kind, threshold) from bakery_private.staff_approval_thresholds
    ), '{}'::jsonb),
    'requests', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id, 'kind', a.kind, 'payload', a.payload, 'reason', a.reason,
        'status', case when a.status in ('pending','approved') and a.expires_at <= now()
          then 'expired' else a.status end,
        'requested_at', a.requested_at, 'requester', a.requester,
        'requester_name', p.name, 'is_mine', a.requester = v_actor
      ) order by a.requested_at desc, a.id)
      from (
        select * from bakery_private.staff_approval_requests
        where v_owner or requester = v_actor
        order by requested_at desc, id limit 100
      ) a left join public.profiles p on p.id = a.requester
    ), '[]'::jsonb)
  );
end;
$$;

create function public.request_staff_approval(p_kind text, p_payload jsonb, p_reason text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_staff(bakery_private.staff_approval_capability(p_kind));
  v_id uuid;
begin
  if not exists (select 1 from bakery_private.staff_approval_thresholds where kind = p_kind)
    or jsonb_typeof(p_payload) is distinct from 'object'
    or octet_length(p_payload::text) not between 3 and 12000
    or length(trim(coalesce(p_reason, ''))) not between 1 and 200 then
    raise exception 'Provide an approval action and a brief reason.' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('bakery-approval-request:' || v_actor::text, 0));
  select id into v_id from bakery_private.staff_approval_requests
  where requester = v_actor and kind = p_kind and payload = p_payload
    and status in ('pending','approved') and expires_at > now()
  order by requested_at desc limit 1;
  if v_id is not null then return v_id; end if;
  if (select count(*) from bakery_private.staff_approval_requests where requester = v_actor
    and expires_at > now()) >= 30 then
    raise exception 'Wait before submitting another approval request.' using errcode = 'PT429';
  end if;
  insert into bakery_private.staff_approval_requests(kind, payload, reason, requester)
    values (p_kind, p_payload, trim(p_reason), v_actor) returning id into v_id;
  perform bakery_private.audit('staff.approval_requested', v_id, jsonb_build_object('kind', p_kind));
  return v_id;
end;
$$;

create function public.resolve_staff_approval(p_id uuid, p_approve boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := bakery_private.require_staff('approvals');
  v_request bakery_private.staff_approval_requests;
begin
  if p_approve is null then
    raise exception 'Choose an approval decision.' using errcode = '22023';
  end if;
  select * into v_request from bakery_private.staff_approval_requests where id = p_id for update;
  if not found or v_request.status <> 'pending' or v_request.expires_at <= now() then
    raise exception 'This approval is unavailable.' using errcode = 'PT409';
  end if;
  if v_request.requester = v_actor then
    raise exception 'Another owner must review this request.' using errcode = '42501';
  end if;
  if p_approve and not (bakery_private.staff_approval_capability(v_request.kind) = any(
    bakery_private.active_staff_capabilities(bakery_private.effective_staff_role(v_request.requester))
  )) then
    raise exception 'The requester no longer has this staff permission.' using errcode = '42501';
  end if;
  update bakery_private.staff_approval_requests set status = case when p_approve then 'approved' else 'rejected' end,
    decided_by = v_actor, decided_at = now() where id = p_id;
  perform bakery_private.audit('staff.approval_decided', p_id, jsonb_build_object('approved', p_approve));
end;
$$;

create function bakery_private.require_staff_approval(p_kind text, p_value bigint, p_payload jsonb)
returns void language plpgsql set search_path = '' as $$
declare
  v_actor uuid := auth.uid();
  v_threshold bigint;
  v_id uuid;
begin
  select threshold into v_threshold from bakery_private.staff_approval_thresholds where kind = p_kind;
  if v_threshold is null or p_value is null or p_value <= v_threshold or v_actor is null then
    return;
  end if;
  if public.staff_can('approvals') then
    perform bakery_private.audit('staff.owner_sensitive_operation', null,
      jsonb_build_object('kind', p_kind, 'value', p_value));
    return;
  end if;
  select id into v_id from bakery_private.staff_approval_requests
  where requester = v_actor and kind = p_kind and payload = p_payload
    and expires_at > now() and status = 'approved'
  order by decided_at, id limit 1 for update;
  if v_id is null then
    raise exception 'This operation needs owner approval.' using errcode = 'PT428',
      detail = jsonb_build_object('kind', p_kind, 'payload', p_payload, 'value', p_value)::text;
  end if;
  update bakery_private.staff_approval_requests set status = 'used', used_at = now() where id = v_id;
  perform bakery_private.audit('staff.approval_used', v_id, jsonb_build_object('kind', p_kind));
end;
$$;

create function bakery_private.guard_staff_manual_refund()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_payment public.payments;
begin
  select * into strict v_payment from public.payments where id = new.payment_id;
  if v_payment.provider = 'manual' then
    perform bakery_private.require_staff_approval('refund', new.amount,
      jsonb_build_object('source', 'manual', 'order_id', v_payment.order_id, 'amount', new.amount));
  end if;
  return new;
end;
$$;
create trigger staff_approval_manual_refund before insert on public.refunds
for each row execute function bakery_private.guard_staff_manual_refund();

create function bakery_private.guard_staff_item_return()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_prior bigint;
begin
  -- The established return RPC already locks the original order before inserting.
  select coalesce(sum(amount), 0) into v_prior from bakery_private.counter_item_returns
  where order_id = new.order_id;
  perform bakery_private.require_staff_approval('refund', v_prior + new.amount,
    jsonb_build_object('source', 'counter_items', 'order_id', new.order_id,
      'amount', new.amount, 'request', new.request));
  return new;
end;
$$;
create trigger staff_approval_item_return before insert on bakery_private.counter_item_returns
for each row execute function bakery_private.guard_staff_item_return();

create function bakery_private.guard_staff_gateway_refund()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_payment public.payments;
begin
  -- A replay of an already authorized job does not consume another approval.
  if exists (select 1 from bakery_private.razorpay_refund_jobs where payment_id = new.payment_id) then
    return new;
  end if;
  select * into strict v_payment from public.payments where id = new.payment_id;
  perform bakery_private.require_staff_approval('refund', v_payment.amount,
    jsonb_build_object('source', 'gateway', 'order_id', v_payment.order_id, 'amount', v_payment.amount));
  return new;
end;
$$;
create trigger staff_approval_gateway_refund before insert on bakery_private.razorpay_refund_jobs
for each row execute function bakery_private.guard_staff_gateway_refund();

create function bakery_private.guard_staff_credit_limit()
returns trigger language plpgsql set search_path = '' as $$
begin
  perform bakery_private.require_staff_approval('credit_limit', abs(new.credit_limit - old.credit_limit),
    jsonb_build_object('customer_id', new.user_id, 'previous', old.credit_limit, 'limit', new.credit_limit));
  return new;
end;
$$;
create trigger staff_approval_credit_limit before update of credit_limit on bakery_private.shop_credit_accounts
for each row when (old.credit_limit is distinct from new.credit_limit)
execute function bakery_private.guard_staff_credit_limit();

-- Bind approvals to the original typed operation. Locking, current-state price
-- checks and retry behavior stay in the reviewed legacy routines.
do $$
declare
  endpoint record;
  definition text;
begin
  for endpoint in select * from (values
    ('public.adjust_stock(uuid,integer,text,timestamp with time zone)',
      'perform 1 from public.products where id = p_product_id for update;',
      'perform bakery_private.require_staff_approval(''stock'', abs(p_delta::bigint), jsonb_build_object(
        ''source'', ''manual'', ''product_id'', p_product_id, ''delta'', p_delta,
        ''reason'', trim(p_reason), ''expires_at'', p_expires_at));'),
    ('public.discard_shop_inventory(uuid,uuid,integer,text,text)',
      'select * into v_batch from public.inventory_batches where id = p_batch_id for update;',
      'perform bakery_private.require_staff_approval(''stock'', p_quantity, jsonb_build_object(
        ''source'', ''discard'', ''batch_id'', p_batch_id, ''quantity'', p_quantity,
        ''reason'', p_reason, ''note'', v_note));'),
    ('public.review_shop_stock_count(uuid,text)',
      '-- Match checkout''s product-before-batch lock order and reject a stale physical snapshot.',
      'perform bakery_private.require_staff_approval(''stock'', abs(v_count.counted::bigint-v_count.expected),
        jsonb_build_object(''source'', ''count'', ''count_id'', p_id,
          ''expected'', v_count.expected, ''counted'', v_count.counted));'),
    ('public.save_growth_coupon(jsonb)',
      'insert into public.coupons (code, minimum, amount, active, starts_at, ends_at, global_limit, per_user_limit)',
      'if coalesce((p_coupon ->> ''active'')::boolean, true) then
    perform bakery_private.require_staff_approval(''discount'', (p_coupon ->> ''amount'')::bigint,
      jsonb_build_object(''coupon'', p_coupon));
  end if;'),
    ('public.save_growth_membership_benefits(uuid,text,text,boolean,integer)',
      'v_id := public.save_growth_membership(p_id, p_title, p_details, p_active);',
      'if p_active then
    perform bakery_private.require_staff_approval(''discount_percent'', p_discount_percent,
      jsonb_build_object(''program_id'', p_id, ''title'', p_title, ''details'', p_details,
        ''active'', p_active, ''percent'', p_discount_percent));
  end if;')
  ) hooks(signature, anchor, statement)
  loop
    definition := pg_get_functiondef(endpoint.signature::regprocedure);
    if length(definition) - length(replace(definition, endpoint.anchor, '')) <> length(endpoint.anchor) then
      raise exception 'Unexpected staff approval insertion point in %', endpoint.signature;
    end if;
    execute replace(definition, endpoint.anchor, endpoint.statement || E'\n  ' || endpoint.anchor);
  end loop;
end
$$;

revoke all on function bakery_private.staff_approval_capability(text),
  bakery_private.require_staff_approval(text, bigint, jsonb), bakery_private.guard_staff_manual_refund(),
  bakery_private.guard_staff_item_return(), bakery_private.guard_staff_gateway_refund(), bakery_private.guard_staff_credit_limit(),
  public.save_staff_approval_threshold(text,bigint), public.get_staff_approvals(),
  public.request_staff_approval(text,jsonb,text), public.resolve_staff_approval(uuid,boolean)
from public, anon, authenticated, service_role;
grant execute on function public.save_staff_approval_threshold(text,bigint), public.get_staff_approvals(),
  public.request_staff_approval(text,jsonb,text), public.resolve_staff_approval(uuid,boolean) to authenticated;
