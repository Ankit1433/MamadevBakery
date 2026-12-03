create function public.customer_account_deletion_available()
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and not public.is_admin()
    and exists (select 1 from auth.users where id = auth.uid());
$$;

create function public.delete_customer_account(p_account_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_customer uuid := auth.uid();
  v_methods jsonb := nullif(current_setting('request.jwt.claims', true), '')::jsonb -> 'amr';
  v_now numeric := extract(epoch from statement_timestamp());
begin
  if v_customer is null or v_customer is distinct from p_account_id then
    raise exception 'Account deletion is only available to customers.' using errcode = '42501';
  end if;

  -- Checkout and staff grants must reference this Auth row. Serializing on it
  -- makes a just-committed order visible before deciding whether to delete.
  perform 1 from auth.users where id = v_customer for update;
  if not found or public.is_admin() then
    raise exception 'Account deletion is only available to customers.' using errcode = '42501';
  end if;

  -- Use the provider's signed authentication method timestamp. A refreshed
  -- access token does not turn a previous password login into reauthentication.
  if not exists (
    select 1 from jsonb_array_elements(
      case when jsonb_typeof(v_methods) = 'array' then v_methods else '[]'::jsonb end
    ) method
    where method ->> 'method' = 'password'
      and case when jsonb_typeof(method -> 'timestamp') = 'number'
        then (method ->> 'timestamp')::numeric between v_now - 120 and v_now
        else false end
  ) then
    raise exception 'Confirm your password again to delete your account.' using errcode = 'PT422';
  end if;

  if exists (
    select 1 from public.orders o
    left join public.payments p on p.order_id = o.id
    left join bakery_private.razorpay_refund_jobs r on r.payment_id = p.id
    where (o.user_id = v_customer or o.created_by = v_customer)
      and (o.status not in ('delivered', 'cancelled', 'refunded')
        or (o.status = 'delivered' and not o.paid)
        or (o.status = 'cancelled' and o.paid)
        or r.state in ('queued', 'submitted', 'failed'))
  ) then
    raise exception 'Resolve open orders and payments before deleting your account.' using errcode = 'PT409';
  end if;

  update public.deliveries d set contact = '', proof_path = null
  from public.orders o where o.id = d.order_id
    and (o.user_id = v_customer or o.created_by = v_customer);
  update bakery_private.razorpay_reservations r set checkout_token_hash = null,
    checkout_token_expires_at = null
  from public.orders o where o.id = r.order_id
    and (o.user_id = v_customer or o.created_by = v_customer);
  update public.orders
  set customer = '', address = '', phone = '', instructions = '',
    address_id = null, request_payload = '{}'::jsonb
  where user_id = v_customer or created_by = v_customer;
  update public.bulk_order_requests
  set status = 'closed', message = 'Customer account removed', contact = '', staff_note = '',
    needed_on = null, updated_at = now()
  where user_id = v_customer;

  -- Foreign keys remove the profile, preferences, addresses, saved plans and
  -- push registrations, and detach the retained financial and audit records.
  delete from auth.users where id = v_customer;
end;
$$;

revoke execute on function public.customer_account_deletion_available(),
  public.delete_customer_account(uuid) from public, anon, authenticated;
grant execute on function public.customer_account_deletion_available(),
  public.delete_customer_account(uuid) to authenticated;
