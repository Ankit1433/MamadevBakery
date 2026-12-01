\set ON_ERROR_STOP on
begin;

insert into auth.users (id, email, raw_user_meta_data)
values ('90000000-0000-0000-0000-000000000005', 'qa-payment@example.invalid', '{"name":"QA Buyer"}');

set local role authenticated;
set local request.jwt.claim.sub = '90000000-0000-0000-0000-000000000005';

select public.place_order(
  '{"fulfillment":"pickup","request_id":"qa-paid-order","items":{"20000000-0000-0000-0000-000000000001":1}}'
)->>'id' as order_id \gset

do $$
begin
  begin
    perform public.confirm_razorpay_capture('qa-event', 'order_QABakery', 'pay_QABakery', 4500, 'INR');
    raise exception 'A customer accessed the server-only capture receiver';
  exception when insufficient_privilege then
    null;
  end;
end
$$;

reset role;
update public.payments set provider = 'razorpay', provider_order_id = 'order_QABakery'
where order_id = :'order_id';
set local role service_role;
do $$
begin
  begin
    perform public.confirm_razorpay_capture('qa-event', 'order_QABakery', 'pay_QABakery', 4500, 'INR');
    raise exception 'Capture succeeded while the provider was disabled';
  exception when object_not_in_prerequisite_state then
    null;
  end;
end
$$;

reset role;
update public.store_settings set value = 'true'::jsonb where key = 'razorpay';
set local role service_role;
do $$
begin
  begin
    perform public.confirm_razorpay_capture('qa-event', 'order_QABakery', 'pay_QABakery', 4499, 'INR');
    raise exception 'Capture succeeded for an amount different from the order total';
  exception when invalid_parameter_value then
    null;
  end;

  perform public.confirm_razorpay_capture('qa-event', 'order_QABakery', 'pay_QABakery', 4500, 'INR');
  perform public.confirm_razorpay_capture('qa-event', 'order_QABakery', 'pay_QABakery', 4500, 'INR');

  begin
    perform public.confirm_razorpay_capture('qa-event', 'order_QABakery', 'pay_QADifferent', 4500, 'INR');
    raise exception 'A different capture reused the verified gateway event';
  exception when invalid_parameter_value then
    null;
  end;
end
$$;

reset role;
do $$
begin
  if not exists (
    select 1
    from public.orders o
    join public.payments p on p.order_id = o.id
    where o.request_id = 'qa-paid-order'
      and o.paid and p.status = 'paid' and p.provider_payment_id = 'pay_QABakery'
  ) then
    raise exception 'Saved gateway capture did not settle the order';
  end if;
  if (select count(*) from public.payment_webhook_events where event_id = 'qa-event') <> 1 then
    raise exception 'Gateway event retry must have one persisted record';
  end if;
end
$$;

rollback;
