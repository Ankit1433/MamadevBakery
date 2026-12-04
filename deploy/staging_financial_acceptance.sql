-- MamadevBakery staging only. Run the entire file as the SQL Editor database operator.
-- Tests use synthetic identities and records and roll back before reporting success.
-- Ordinary PostgreSQL sequence numbers may still advance.
do $acceptance$
declare
  staff_id uuid := gen_random_uuid();
  buyer_id uuid := gen_random_uuid();
  category_id uuid := gen_random_uuid();
  product_id uuid := gen_random_uuid();
  supplier_id uuid := gen_random_uuid();
  marker text := 'QA acceptance ' || left(product_id::text, 12);
  buyer_email text := 'rollback-buyer-' || buyer_id || '@example.invalid';
  business_day date := date '2001-02-03';
  sale_lines jsonb := jsonb_build_array(jsonb_build_object(
    'product_id', product_id, 'quantity', 1, 'base_quantity', 1));
  invoice_id uuid;
  payment_request uuid := gen_random_uuid();
  expense_request uuid := gen_random_uuid();
  expense_reversal uuid := gen_random_uuid();
  closing_request uuid := gen_random_uuid();
  account_id uuid;
  sale_id uuid;
  credit_request uuid := gen_random_uuid();
  credit_sale jsonb;
  schedule_id uuid;
  recurring_order jsonb;
  today date := (now() at time zone 'Asia/Kolkata')::date;
  totals jsonb;
  expected_cash bigint;
  closing_id uuid;
  ledger jsonb;
begin
  begin
    if bakery_private.flag('razorpay') or bakery_private.flag('notifications') then
      raise exception 'Expected external integrations to be disabled for staging acceptance.';
    end if;

    insert into auth.users(id, email, raw_user_meta_data) values
      (staff_id, 'rollback-owner-' || staff_id || '@example.invalid', jsonb_build_object('name', marker)),
      (buyer_id, buyer_email, jsonb_build_object('name', marker));
    insert into bakery_private.staff_members(user_id, role, active) values (staff_id, 'owner', true);
    insert into public.categories(id, name) values (category_id, marker);
    insert into public.products(id, category_id, name, price, mrp, cost)
      values (product_id, category_id, marker, 6000, 6000, 1000);
    insert into public.suppliers(id, name) values (supplier_id, marker);

    set local role authenticated;
    perform set_config('request.jwt.claim.sub', staff_id::text, true);
    perform public.save_retail_counter_enabled(true);
    perform public.adjust_stock(product_id, 3, marker);
    account_id := public.approve_shop_credit(buyer_email, 6000);
    sale_id := (public.place_retail_counter_order(gen_random_uuid(), sale_lines, 'udhar', account_id, 6000)
                ->> 'id')::uuid;
    perform public.record_shop_credit_entry(gen_random_uuid(), account_id,
      today, -6000, marker);
    perform public.record_counter_item_return(sale_id, gen_random_uuid(),
      jsonb_build_object(product_id, 1), marker);

    perform set_config('request.jwt.claim.sub', buyer_id::text, true);
    if (public.get_my_store_credit() ->> 'balance')::bigint is distinct from 6000::bigint then
      raise exception 'Refund did not create the expected positive store credit.';
    end if;

    perform set_config('request.jwt.claim.sub', staff_id::text, true);
    credit_sale := public.place_retail_counter_order(credit_request, sale_lines,
      'store_credit', account_id, 6000);
    if credit_sale ->> 'tender' is distinct from 'store_credit'
      or (credit_sale ->> 'payment_due')::bigint is distinct from 0::bigint
      or (credit_sale ->> 'id') is distinct from
        (public.place_retail_counter_order(credit_request, sale_lines, 'store_credit', account_id, 6000) ->> 'id') then
      raise exception 'Store credit tender, cash due, or duplicate receipt was incorrect.';
    end if;

    perform set_config('request.jwt.claim.sub', buyer_id::text, true);
    if (public.get_my_store_credit() ->> 'balance')::bigint is distinct from 0::bigint then
      raise exception 'The store credit payment did not debit the balance exactly once.';
    end if;
    begin
      perform public.get_shop_cash_day(business_day);
      raise exception 'The customer accessed the cash day.';
    exception when insufficient_privilege then
      null;
    end;
    perform set_config('request.jwt.claim.sub', staff_id::text, true);

    invoice_id := public.receive_shop_purchase(jsonb_build_object(
      'request_id', gen_random_uuid(), 'supplier_id', supplier_id, 'invoice_number', marker,
      'purchased_on', business_day, 'lines', jsonb_build_array(jsonb_build_object(
        'product_id', product_id, 'quantity', 2, 'unit_cost', 500))));
    perform public.record_shop_supplier_payment(payment_request, invoice_id, business_day, 400, marker);
    ledger := public.shop_financial_snapshot();
    if not exists (select 1 from jsonb_array_elements(ledger -> 'payables') entry
        where entry ->> 'id' = invoice_id::text and (entry ->> 'due')::bigint = 600) then
      raise exception 'Supplier payment did not reduce the synthetic invoice due.';
    end if;
    perform public.record_shop_supplier_payment(gen_random_uuid(), invoice_id, business_day,
      400, marker, payment_request);

    perform public.record_shop_expense(expense_request, business_day, 'supplies', 750, marker);
    perform public.record_shop_expense(expense_reversal, business_day, 'supplies', 750, marker, expense_request);
    ledger := public.shop_financial_snapshot();
    if not exists (select 1 from jsonb_array_elements(ledger -> 'payables') entry
        where entry ->> 'id' = invoice_id::text and (entry ->> 'due')::bigint = 1000)
      or not exists (select 1 from jsonb_array_elements(ledger -> 'expenses') entry
        where entry ->> 'id' = expense_request::text and (entry ->> 'amount')::bigint = 750)
      or not exists (select 1 from jsonb_array_elements(ledger -> 'expenses') entry
        where entry ->> 'id' = expense_reversal::text and (entry ->> 'amount')::bigint = -750) then
      raise exception 'Supplier payment or expense reversal did not reconcile.';
    end if;

    totals := public.get_shop_cash_day(business_day);
    if totals -> 'closings' is distinct from '[]'::jsonb
      or totals -> 'movements' is distinct from '[]'::jsonb
      or (totals #>> '{figures,counter_cash}')::bigint is distinct from 0::bigint
      or (totals #>> '{figures,order_cash}')::bigint is distinct from 0::bigint
      or (totals #>> '{figures,cash_refunds}')::bigint is distinct from 0::bigint then
      raise exception 'The fixed historical cash date already has activity.';
    end if;
    perform public.record_shop_cash_movement(gen_random_uuid(), business_day, 'in', 1250, marker);
    perform public.record_shop_cash_movement(gen_random_uuid(), business_day, 'out', 500, marker);
    expected_cash := 1000 + 1250 - 500;
    closing_id := public.close_shop_cash_day(closing_request, business_day,
      1000, expected_cash, marker, null, expected_cash);
    if public.close_shop_cash_day(closing_request, business_day,
        1000, expected_cash, marker, null, expected_cash) is distinct from closing_id
      or (public.get_shop_cash_day(business_day) #>> '{closings,0,expected_cash}')::bigint
          is distinct from expected_cash then
      raise exception 'Daily closing amount or retry did not reconcile.';
    end if;

    perform public.save_growth_flags('{"recurring_orders":true}');
    perform set_config('request.jwt.claim.sub', buyer_id::text, true);
    schedule_id := public.submit_growth_recurring(jsonb_build_object(
      'consent', true, 'next_on', today, 'fulfillment', 'pickup',
      'items', jsonb_build_object(product_id, 1)));
    perform set_config('request.jwt.claim.sub', staff_id::text, true);
    perform public.review_growth_recurring(schedule_id, true);
    recurring_order := public.generate_growth_recurring(schedule_id);
    if recurring_order ->> 'payment' is distinct from 'cash'
      or recurring_order ->> 'fulfillment' is distinct from 'pickup'
      or recurring_order ->> 'status' is distinct from 'placed' then
      raise exception 'The approved recurring plan did not produce the expected cash pickup.';
    end if;
    begin
      perform public.generate_growth_recurring(schedule_id);
      raise exception 'The recurring plan generated another order before the next date.';
    exception when invalid_parameter_value then
      null;
    end;
    perform set_config('request.jwt.claim.sub', buyer_id::text, true);
    if not exists (select 1 from jsonb_array_elements(public.growth_customer_data() -> 'plans') plan
        where plan ->> 'id' = schedule_id::text and (plan ->> 'next_on')::date = today + 7) then
      raise exception 'The customer plan did not advance by seven days.';
    end if;

    -- SQLSTATE is caught only after all assertions pass. PostgreSQL rolls back
    -- the block that created the fixtures, including the temporary flag change.
    raise sqlstate 'PZ901' using message = 'Rollback successful acceptance fixtures.';
  exception when sqlstate 'PZ901' then
    null;
  end;
end;
$acceptance$;

select 'Store credit, supplier payment, expense, cash closing and one recurring plan passed. Test records rolled back.' as result;
