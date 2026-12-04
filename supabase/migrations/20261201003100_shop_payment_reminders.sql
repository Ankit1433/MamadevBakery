-- Reminders are locally prepared drafts. A staff member must select the
-- recipient and send the message outside the app, after verifying consent.
create table bakery_private.shop_payment_reminder_schedule (
  party text not null check (party in ('customer', 'supplier')),
  target_id uuid not null,
  due_on date not null check (isfinite(due_on)),
  repeat_days integer not null check (repeat_days between 3 and 90),
  locale text not null check (locale in ('en','gu','hi')),
  manual_opt_in boolean not null default false,
  recorded_by uuid references auth.users on delete set null,
  updated_at timestamptz not null default now(),
  primary key (party, target_id)
);

create table bakery_private.shop_payment_reminder_history (
  request_id uuid primary key,
  party text not null,
  target_id uuid not null,
  due_on date not null,
  outstanding bigint not null check (outstanding > 0),
  locale text not null,
  prepared_by uuid references auth.users on delete set null,
  prepared_at timestamptz not null default now(),
  foreign key (party, target_id) references bakery_private.shop_payment_reminder_schedule (party, target_id)
);
create index shop_payment_reminder_history_target_idx
  on bakery_private.shop_payment_reminder_history (party, target_id, prepared_at desc);

alter table bakery_private.shop_payment_reminder_schedule enable row level security;
alter table bakery_private.shop_payment_reminder_history enable row level security;
revoke all on bakery_private.shop_payment_reminder_schedule, bakery_private.shop_payment_reminder_history
  from public, anon, authenticated, service_role;

create function bakery_private.shop_payment_targets()
returns table (party text, target_id uuid, label text, outstanding bigint)
language sql stable set search_path = '' as $$
  with credit as (
    select account_id, sum(amount)::bigint as amount
    from bakery_private.shop_credit_entries group by account_id
  ), bills as (
    select purchase_id, sum(amount)::bigint as amount
    from bakery_private.shop_supplier_payment_entries group by purchase_id
  )
  select 'customer', a.id, coalesce(nullif(p.name, ''), u.email, 'Customer'),
    greatest(coalesce(c.amount, 0), 0)
  from bakery_private.shop_credit_accounts a
  join auth.users u on u.id = a.user_id
  left join public.profiles p on p.id = a.user_id
  left join credit c on c.account_id = a.id
  union all
  select 'supplier', i.id, s.name || ' · ' || i.invoice_number,
    greatest(i.total - coalesce(b.amount, 0), 0)
  from public.inventory_purchases i join public.suppliers s on s.id = i.supplier_id
  left join bills b on b.purchase_id = i.id;
$$;

create function public.list_shop_payment_reminders()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  perform bakery_private.require_staff('accounting');
  return coalesce((
    select jsonb_agg(to_jsonb(x) order by x.ready desc, x.due_on nulls last, x.outstanding desc, x.target_id)
    from (
      select t.*, s.due_on, s.repeat_days, s.locale, coalesce(s.manual_opt_in, false) as manual_opt_in,
        case when s.due_on is not null then greatest(today - s.due_on, 0) end as overdue_days,
        last.prepared_at,
        coalesce(s.manual_opt_in and t.outstanding > 0 and s.due_on <= today
          and (last.prepared_at is null or last.prepared_at <= now() - make_interval(days => s.repeat_days)), false) as ready
      from bakery_private.shop_payment_targets() t
      left join bakery_private.shop_payment_reminder_schedule s using (party, target_id)
      left join lateral (
        select h.prepared_at from bakery_private.shop_payment_reminder_history h
        where h.party = t.party and h.target_id = t.target_id
        order by h.prepared_at desc limit 1
      ) last on true
      where t.outstanding > 0 or s.target_id is not null
      order by ready desc, s.due_on nulls last, t.outstanding desc, t.target_id limit 100
    ) x
  ), '[]'::jsonb);
end;
$$;

create function public.get_shop_payment_reminder_history(p_party text, p_target uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  target record;
begin
  perform bakery_private.require_staff('accounting');
  select * into target from bakery_private.shop_payment_targets() t
  where t.party = p_party and t.target_id = p_target;
  if not found then
    raise exception 'Choose an existing account or supplier invoice.' using errcode = '22023';
  end if;

  return jsonb_build_object(
    'outstanding', target.outstanding,
    'payments', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.occurred_on desc, x.id)
      from (
        select e.id, e.occurred_on, -e.amount as amount from bakery_private.shop_credit_entries e
        where p_party = 'customer' and e.account_id = p_target and e.amount < 0
        union all
        select e.id, e.occurred_on, e.amount from bakery_private.shop_supplier_payment_entries e
        where p_party = 'supplier' and e.purchase_id = p_target
        order by occurred_on desc, id limit 20
      ) x
    ), '[]'::jsonb),
    'drafts', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.prepared_at desc)
      from (
        select h.prepared_at, h.outstanding, h.locale from bakery_private.shop_payment_reminder_history h
        where h.party = p_party and h.target_id = p_target order by h.prepared_at desc limit 20
      ) x
    ), '[]'::jsonb)
  );
end;
$$;

create function public.configure_shop_payment_reminder(
  p_party text, p_target uuid, p_due_on date, p_repeat_days integer, p_locale text, p_manual_opt_in boolean
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := bakery_private.require_staff('accounting');
  today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  if p_due_on is null or not isfinite(p_due_on) or p_due_on not between date '2000-01-01' and today + 730
    or p_repeat_days is null or p_repeat_days not between 3 and 90
    or p_locale is null or p_locale not in ('en','gu','hi') or p_manual_opt_in is null
    or not exists (select 1 from bakery_private.shop_payment_targets() t where t.party = p_party and t.target_id = p_target) then
    raise exception 'Choose a valid account, due date, language and reminder interval.' using errcode = '22023';
  end if;
  insert into bakery_private.shop_payment_reminder_schedule (party,target_id,due_on,repeat_days,locale,manual_opt_in,recorded_by)
  values (p_party,p_target,p_due_on,p_repeat_days,p_locale,p_manual_opt_in,actor)
  on conflict (party,target_id) do update set due_on = excluded.due_on, repeat_days = excluded.repeat_days,
    locale = excluded.locale, manual_opt_in = excluded.manual_opt_in, recorded_by = excluded.recorded_by, updated_at = now();
  perform bakery_private.audit('reminder.configured', p_target, jsonb_build_object('party', p_party));
end;
$$;

create function public.prepare_shop_payment_reminder(p_party text, p_target uuid, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  actor uuid := bakery_private.require_staff('accounting');
  today date := (now() at time zone 'Asia/Kolkata')::date;
  schedule bakery_private.shop_payment_reminder_schedule;
  prior bakery_private.shop_payment_reminder_history;
  balance bigint;
begin
  if p_request_id is null or p_target is null or p_party is null or p_party not in ('customer','supplier') then
    raise exception 'Choose a valid reminder.' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(p_request_id::text, 99114));
  select * into schedule from bakery_private.shop_payment_reminder_schedule s
  where s.party = p_party and s.target_id = p_target for update;
  if not found or not schedule.manual_opt_in or schedule.due_on > today then
    raise exception 'Reminder consent or due-date requirements are not met.' using errcode = '22023';
  end if;

  -- Match the target-row locking used by the financial ledger writers.
  if p_party = 'customer' then
    perform 1 from bakery_private.shop_credit_accounts a where a.id = p_target for update;
  else
    perform 1 from public.inventory_purchases i where i.id = p_target for update;
  end if;
  select t.outstanding into balance from bakery_private.shop_payment_targets() t
  where t.party = p_party and t.target_id = p_target;
  if balance is null or balance <= 0 then
    raise exception 'There is no outstanding balance for this reminder.' using errcode = '22023';
  end if;

  select * into prior from bakery_private.shop_payment_reminder_history h where h.request_id = p_request_id;
  if found then
    if (prior.party, prior.target_id, prior.prepared_by, prior.outstanding, prior.locale, prior.due_on)
        is distinct from (p_party, p_target, actor, balance, schedule.locale, schedule.due_on) then
      raise exception 'The reminder request or balance has changed.' using errcode = 'PT409';
    end if;
  else
    if exists (
      select 1 from bakery_private.shop_payment_reminder_history h
      where h.party = p_party and h.target_id = p_target
        and h.prepared_at > now() - make_interval(days => schedule.repeat_days)
    ) then
      raise exception 'A reminder was already prepared during this interval.' using errcode = 'PT409';
    end if;
    insert into bakery_private.shop_payment_reminder_history
      (request_id, party, target_id, due_on, outstanding, locale, prepared_by)
      values (p_request_id, p_party, p_target, schedule.due_on, balance, schedule.locale, actor)
      returning * into prior;
    perform bakery_private.audit('reminder.draft_prepared',p_target,jsonb_build_object('party',p_party));
  end if;
  return jsonb_build_object('due_on', prior.due_on, 'outstanding', prior.outstanding,
    'locale', prior.locale, 'overdue_days', greatest(today - prior.due_on, 0),
    'prepared_at', prior.prepared_at);
end;
$$;

revoke execute on function bakery_private.shop_payment_targets(), public.list_shop_payment_reminders(),
  public.get_shop_payment_reminder_history(text,uuid),
  public.configure_shop_payment_reminder(text,uuid,date,integer,text,boolean),
  public.prepare_shop_payment_reminder(text,uuid,uuid) from public, anon, authenticated, service_role;
grant execute on function public.list_shop_payment_reminders(), public.get_shop_payment_reminder_history(text,uuid),
  public.configure_shop_payment_reminder(text,uuid,date,integer,text,boolean),
  public.prepare_shop_payment_reminder(text,uuid,uuid) to authenticated;
