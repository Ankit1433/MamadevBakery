"""Hosted customer checks using explicitly marked, isolated QA fixtures."""

import os
from uuid import uuid4

from staging_acceptance import AcceptanceError, ApiError, FIXTURE_PREFIX, check, denied, one, uuid_value


class FixtureUnavailable(AcceptanceError):
    """The operator has yet to supply a fixture or enable a feature."""


def fixture(condition, message):
    if not condition:
        raise FixtureUnavailable(message)


def fixture_id(name):
    fixture(os.environ.get(name), f'Set {name} to an approved synthetic fixture.')
    return uuid_value(os.environ[name], name)


def catalogue_product(api, token, product_id):
    products = api.rpc('list_products', {'p_include_inactive': False}, token)
    matches = [product for product in products if product['id'] == product_id]
    fixture(len(matches) == 1, 'The synthetic product must appear in the customer catalogue.')
    product = matches[0]
    fixture(product['name'].startswith(FIXTURE_PREFIX)
            and product['active'] is True and product['price'] > 0,
            'Use an active product marked for QA acceptance.')
    return product


def cash_only(api, sessions):
    fixture('OWNER' in sessions, 'The dedicated owner session is required for fixture cleanup.')
    for account in ('CUSTOMER_1', 'CUSTOMER_2'):
        push = api.rpc('bakery_push_preferences', {'p_installation': str(uuid4())}, sessions[account][1])
        fixture(push.get('available') is False, 'Staging order push must already be disabled.')
    fixture(api.rpc('razorpay_enabled', {}, sessions['OWNER'][1]) is False,
            'Staging Razorpay must already be disabled.')


def membership_read(api, sessions):
    for account in ('CUSTOMER_1', 'CUSTOMER_2'):
        view = api.rpc('get_growth_retention', {}, sessions[account][1])
        check(isinstance(view, dict) and isinstance(view.get('programs'), list)
              and isinstance(view.get('feedback'), list) and 'membership' in view,
              'Membership read did not return the expected customer data.')
        check(all('user_id' not in row and 'staff_note' not in row for row in view['feedback']),
              'Membership read returned restricted feedback fields.')
    return 'Both dedicated accounts could read their retention view.'


def membership_checkout(api, sessions, flags):
    fixture(flags.get('growth_memberships') is True
            and flags.get('growth_membership_discounts') is True,
            'Memberships and membership discounts must already be enabled.')
    token = sessions['CUSTOMER_1'][1]
    program_id = fixture_id('TEST_GROWTH_MEMBERSHIP_ID')
    product_id = fixture_id('TEST_GROWTH_PRODUCT_ID')
    product = catalogue_product(api, token, product_id)
    view = api.rpc('get_growth_retention', {}, token)
    fixture(view.get('membership') is None, 'Use a dedicated customer without an existing membership.')
    programs = [row for row in view['programs'] if row['id'] == program_id]
    fixture(len(programs) == 1 and programs[0]['title'].startswith(FIXTURE_PREFIX)
            and programs[0].get('discount_percent', 0) > 0,
            'Use an active membership marked for QA acceptance with a positive discount.')
    request = {'fulfillment': 'pickup', 'payment': 'cash', 'items': {product_id: 1}}
    baseline = api.rpc('quote_order', {'p_request': request}, token)
    check(baseline['subtotal'] == product['price'] and baseline['discount'] == 0,
          'The pre-enrollment price did not match the synthetic catalogue product.')
    try:
        api.rpc('set_my_growth_membership', {'p_program_id': program_id}, token)
        subscribed = api.rpc('get_growth_retention', {}, token).get('membership')
        check(isinstance(subscribed, dict) and subscribed.get('id') == program_id,
              'The dedicated customer could not read their enrollment.')
        quoted = api.rpc('quote_order', {'p_request': request}, token)
        cap = product['price'] * programs[0]['discount_percent'] // 100
        check(quoted['subtotal'] == baseline['subtotal']
              and quoted['delivery'] == baseline['delivery'] and 0 < quoted['discount'] <= cap,
              'The membership price did not match the configured discount and server margin limit.')
    finally:
        api.rpc('set_my_growth_membership', {'p_program_id': None}, token)
        check(api.rpc('get_growth_retention', {}, token).get('membership') is None,
              'The test membership was still active after cleanup.')
    return 'Confirmed enrollment and a bounded server discount, then cleared the test membership.'


def order_rows(api, token, **filters):
    return api.rows('orders', {'select': 'id,status,payment,paid,total', **filters}, token)


def cancel_fixture(api, owner, token, order):
    order_id = uuid_value(order['id'], 'Synthetic order')
    if order['status'] != 'cancelled':
        check(order['status'] == 'placed', 'A fixture order requires manual cleanup.')
        api.rpc('update_order', {'p_id': order_id, 'p_status': 'cancelled'}, owner)
    updated = one(order_rows(api, token, id=f'eq.{order_id}'), 'cancelled customer order')
    check(updated['status'] == 'cancelled', 'The test order was still open after cleanup.')


def ledger(api, token, order_id):
    return api.rows('loyalty_transactions', {
        'select': 'kind,points', 'order_id': f'eq.{order_id}',
    }, token)


def loyalty_balance(api, token):
    points = api.rpc('growth_customer_data', {}, token)['loyalty_points']
    check(type(points) is int and points >= 0, 'The customer loyalty balance was invalid.')
    return points


def loyalty_checkout(api, sessions, flags):
    fixture(flags.get('loyalty') is True and flags.get('loyalty_redemption') is True,
            'Loyalty and redemption must already be enabled.')
    token = sessions['CUSTOMER_1'][1]
    peer = sessions['CUSTOMER_2'][1]
    owner = sessions['OWNER'][1]
    product_id = fixture_id('TEST_GROWTH_PRODUCT_ID')
    product = catalogue_product(api, token, product_id)
    fixture(product['stock'] >= 2, 'The synthetic product needs at least two stock units.')
    balance = loyalty_balance(api, token)
    peer_balance = loyalty_balance(api, peer)
    fixture(balance >= 1, 'Use a dedicated account with a redeemable point.')
    marker = f'qa-accept-growth-{uuid4().hex}'
    request = {
        'request_id': marker, 'fulfillment': 'pickup', 'payment': 'cash',
        'items': {product_id: 1}, 'loyalty_points': 1,
        'instructions': 'QA Acceptance loyalty test. Do not fulfil physically.',
    }
    try:
        quote = api.rpc('quote_order', {'p_request': request}, token)
    except ApiError as error:
        if error.code == '22023':
            raise FixtureUnavailable('Use a dedicated account with a redeemable point and sufficient test product margin.') from None
        raise
    check(quote == {'subtotal': product['price'], 'delivery': 0, 'discount': 100},
          'Redeeming one point should subtract exactly 100 paise.')
    try:
        order = api.rpc('place_order', {'p_request': request}, token)
        order_id = uuid_value(order.get('id'), 'Synthetic loyalty order')
        replay = api.rpc('place_order', {'p_request': request}, token)
        check(replay.get('id') == order_id, 'The retry generated a second loyalty order.')
        stored = one(order_rows(api, token, id=f'eq.{order_id}'), 'loyalty order')
        check(stored['total'] == product['price'] - 100 and stored['paid'] is False,
              'The stored amount did not match the loyalty quote.')
        check(loyalty_balance(api, token) == balance - 1 and loyalty_balance(api, peer) == peer_balance,
              'The checkout and retry did not deduct exactly one point from the ordering account.')
        denied(lambda: ledger(api, token, order_id))
        denied(lambda: ledger(api, peer, order_id))
        check(catalogue_product(api, token, product_id)['stock'] == product['stock'] - 1,
              'Loyalty checkout did not allocate a synthetic stock unit.')
    finally:
        for order in order_rows(api, token, request_id=f'eq.{marker}'):
            cancel_fixture(api, owner, token, order)
        check(loyalty_balance(api, token) == balance and loyalty_balance(api, peer) == peer_balance,
              'Cancellation did not restore the ordering account balance.')
        check(catalogue_product(api, token, product_id)['stock'] == product['stock'],
              'Cleanup did not restore the synthetic loyalty stock.')
    return 'Verified one point debit, retry identity, direct ledger denial and stock and balance restoration.'


def my_groups(api, token):
    return api.rpc('list_my_growth_groups', {}, token)


def group_status(api, group_id, token):
    return one([row for row in my_groups(api, token) if row['id'] == group_id], 'fixture group')


def group_fixture(api, sessions, product_id, slot_id):
    addresses = []
    for index, account in enumerate(('CUSTOMER_1', 'CUSTOMER_2'), start=1):
        user_id, token = sessions[account]
        address_id = fixture_id(f'TEST_GROWTH_ADDRESS_{index}_ID')
        matches = api.rows('customer_addresses', {
            'select': 'id,user_id,zone_id,label', 'id': f'eq.{address_id}',
        }, token)
        fixture(len(matches) == 1 and matches[0]['user_id'] == user_id
                and matches[0]['label'].startswith(FIXTURE_PREFIX),
                'Both customers need their own marked synthetic address.')
        addresses.append(matches[0])
    owner_token = sessions['CUSTOMER_1'][1]
    zone_id = addresses[0]['zone_id']
    fixture(addresses[1]['zone_id'] == zone_id, 'Use two synthetic addresses in the same delivery zone.')
    slots = api.rpc('list_growth_slots', {'p_zone_id': zone_id}, owner_token)
    matching = [row for row in slots if row['id'] == slot_id]
    fixture(len(matching) == 1 and matching[0]['society'].startswith(FIXTURE_PREFIX)
            and matching[0]['remaining'] >= 2,
            'Use an upcoming marked society slot with at least two places.')
    fixture(all(row['slot_id'] != slot_id for row in my_groups(api, owner_token)),
            'Use a fresh synthetic slot dedicated to this acceptance run.')
    product = catalogue_product(api, owner_token, product_id)
    zone = one(api.rows('delivery_zones', {
        'select': 'minimum,fee,free_delivery_threshold', 'id': f'eq.{zone_id}',
    }, owner_token), 'synthetic group delivery zone')
    quantity = max(1, (zone['minimum'] + product['price'] - 1) // product['price'])
    fixture(quantity <= 20 and product['stock'] > 2 * quantity,
            'Use sufficient marked stock for two minimum-value baskets and a positive remainder.')
    subtotal = product['price'] * quantity
    threshold = zone['free_delivery_threshold']
    fee = 0 if threshold is not None and subtotal >= threshold else zone['fee']
    return addresses, quantity, subtotal, fee, product['stock']


def verify_group_order(api, group, address, token, peer, items, subtotal, fee):
    quote = api.rpc('save_growth_group_basket', {
        'p_group_id': group, 'p_address_id': address['id'], 'p_items': items,
    }, token)
    check(quote['subtotal'] == subtotal and quote['delivery'] == fee
          and 0 <= quote['discount'] <= subtotal,
          'The group quote did not match the marked product and delivery fee.')
    total = subtotal + fee - quote['discount']
    request = {'p_group_id': group, 'p_expected_total': total}
    order_id = uuid_value(api.rpc('place_growth_group_basket', request, token), 'Group fixture order')
    check(api.rpc('place_growth_group_basket', request, token) == order_id,
          'The retry generated a second group order.')
    order = one(order_rows(api, token, id=f'eq.{order_id}'), 'group cash order')
    check(order['payment'] == 'cash' and order['paid'] is False and order['total'] == total,
          'The group customer did not see their own unpaid cash total.')
    check(group_status(api, group, token)['my_order_id'] == order_id
          and group_status(api, group, peer)['my_order_id'] != order_id
          and order_rows(api, peer, id=f'eq.{order_id}') == [],
          'A group customer could see the other customer’s order.')


def society_group(api, sessions, flags):
    fixture(flags.get('society_delivery') is True and flags.get('growth_group_baskets') is True,
            'Society delivery and group baskets must already be enabled.')
    first, second, staff = (sessions[account][1] for account in ('CUSTOMER_1', 'CUSTOMER_2', 'OWNER'))
    product_id = fixture_id('TEST_GROWTH_PRODUCT_ID')
    slot_id = fixture_id('TEST_GROWTH_SLOT_ID')
    addresses, quantity, subtotal, fee, stock = group_fixture(api, sessions, product_id, slot_id)
    group = None
    try:
        group = uuid_value(api.rpc('create_growth_group', {
            'p_slot_id': slot_id, 'p_address_id': addresses[0]['id'],
        }, first), 'Synthetic society group')
        check(all(row['id'] != group for row in my_groups(api, second)),
              'The guest could see the group before joining.')
        invite = uuid_value(group_status(api, group, first)['invite_code'], 'Synthetic group invite')
        check(api.rpc('join_growth_group', {'p_invite_code': invite}, second) == group,
              'The guest could not join the fixture group.')
        guest = group_status(api, group, second)
        check(guest['invite_code'] is None and guest['owner'] is False and guest['my_address_id'] is None,
              'The guest received owner-only information.')
        for address, token, peer in zip(addresses, (first, second), (second, first), strict=True):
            verify_group_order(api, group, address, token, peer,
                               {product_id: quantity}, subtotal, fee)
        check(catalogue_product(api, first, product_id)['stock'] == stock - 2 * quantity,
              'The group orders allocated the wrong stock quantity.')
    finally:
        # The slot is reserved exclusively for this run. This finds a group
        # even if the server committed creation before its response was lost.
        if group is None:
            owns_fixture = [row for row in my_groups(api, first)
                            if row['slot_id'] == slot_id and row['owner'] is True]
            if owns_fixture:
                group = uuid_value(one(owns_fixture, 'exclusive QA group')['id'], 'Synthetic society group')
        if group is not None:
            api.rpc('close_growth_group', {'p_group_id': group}, first)
            for token in (first, second):
                for order in order_rows(api, token, request_id=f'eq.group:{group}'):
                    cancel_fixture(api, staff, token, order)
            check(group_status(api, group, first)['accepting_members'] is False,
                  'The test group was still accepting members after cleanup.')
        check(catalogue_product(api, first, product_id)['stock'] == stock,
              'Cleanup did not restore the synthetic group stock.')
    return 'Verified two separately owned unpaid cash orders, retry identity, and stock restoration after cancellation.'


def run_customer_growth(api, report, sessions, *, execute_fixtures=False):
    """Record read-only and opt-in customer cases with sanitized evidence."""
    cases = (
        ('C-07B', 'Membership enrollment and server discount',
         'Enroll in a marked programme, verify its discount and clear the membership.', membership_checkout),
        ('C-07C', 'Loyalty redemption, retry and reversal',
         'Debit one point once, isolate the ledger and reverse the debit on cancellation.', loyalty_checkout),
        ('C-07D', 'Society ownership, cash total and stock',
         'Place and cancel one independently owned cash order per invited customer.', society_group),
    )
    expected = 'Both signed-in customers can read their own retention records.'
    ready = {'CUSTOMER_1', 'CUSTOMER_2'}.issubset(sessions)
    if ready:
        report.attempt('C-07A', 'Customer retention read', expected, lambda: membership_read(api, sessions))
    else:
        report.record('C-07A', 'Customer retention read', expected, 'Both dedicated customer sessions are required.', 'Blocked')
    for key, title, expected, operation in cases:
        if not ready or not execute_fixtures:
            report.record(key, title, expected, 'Dedicated sessions and explicit growth fixture execution are required.', 'Blocked')
            continue
        try:
            cash_only(api, sessions)
            flags = api.rpc('growth_flags', {}, sessions['CUSTOMER_1'][1])
            actual = operation(api, sessions, flags)
        except FixtureUnavailable as error:
            report.record(key, title, expected, str(error), 'Blocked')
        except ApiError as error:
            status = 'Blocked' if error.code in {'PGRST202', '42883'} else 'Fail'
            report.record(key, title, expected, str(error), status)
        except AcceptanceError as error:
            report.record(key, title, expected, str(error), 'Fail')
        except (AttributeError, KeyError, TypeError, ValueError):
            report.record(key, title, expected, 'API response did not match the expected fixture schema.', 'Fail')
        else:
            report.record(key, title, expected, actual, 'Pass')
