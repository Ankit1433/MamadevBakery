#!/usr/bin/env python3
"""Run read-only checks and, with --execute, disposable cash-order acceptance."""

import argparse
from getpass import getpass
import json
import os
import re
import sys
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from uuid import UUID, uuid4


STAGING_PROJECT = 'xioavpiakcvwxumpwvoe'
STAGING_URL = f'https://{STAGING_PROJECT}.supabase.co'
FIXTURE_PREFIX = 'QA Acceptance '
OPEN_STATUSES = {
    'placed', 'confirmed', 'preparing', 'packed', 'ready_for_pickup', 'out_for_delivery',
}


class AcceptanceError(Exception):
    pass


class ApiError(AcceptanceError):
    def __init__(self, step, status, code):
        self.status = status
        self.code = code
        super().__init__(f'{step} failed with HTTP {status} ({code}).')


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # Never forward a bearer token, password or API key to another endpoint.
        return None


def check(condition, message):
    if not condition:
        raise AcceptanceError(message)


def uuid_value(value, field):
    try:
        parsed = UUID(value)
        if parsed.int:
            return str(parsed)
    except (TypeError, ValueError, AttributeError):
        pass
    raise AcceptanceError(f'{field} must be a nonzero UUID.')


def target(local):
    configured_url = os.environ.get('SUPABASE_URL', '').strip().rstrip('/')
    project = os.environ.get('SUPABASE_PROJECT_REF', '').strip()
    if not local:
        check(project == STAGING_PROJECT and configured_url in ('', STAGING_URL),
              'Set SUPABASE_PROJECT_REF to the approved staging project. Other hosted targets are blocked.')
        return STAGING_URL

    configured_url = configured_url or 'http://127.0.0.1:54321'
    parts = urlsplit(configured_url)
    check(not project and parts.scheme in ('http', 'https')
          and parts.hostname in ('127.0.0.1', '::1', 'localhost')
          and parts.username is None and parts.password is None
          and not parts.path and not parts.query and not parts.fragment,
          '--local accepts only a loopback Supabase origin and no hosted project reference.')
    return configured_url


def input_secret(name):
    value = os.environ.get(name)
    if not value and sys.stdin.isatty() and sys.stderr.isatty():
        value = getpass(f'{name}: ')
    check(value, f'Provide {name} in the protected process environment or in an interactive prompt.')
    return value


class Api:
    def __init__(self, url, key):
        self.url = url
        self.key = key
        self.opener = build_opener(NoRedirect())

    def request(self, path, *, body=None, token=None, method=None, description):
        headers = {'apikey': self.key, 'Content-Type': 'application/json'}
        if token:
            headers['Authorization'] = f'Bearer {token}'
        payload = None if body is None else json.dumps(body).encode()
        try:
            with self.opener.open(Request(self.url + path, payload, headers, method=method), timeout=20) as response:
                data = response.read()
        except HTTPError as error:
            try:
                detail = json.load(error)
                code = detail.get('error_code') or detail.get('code')
            except (ValueError, AttributeError, OSError):
                code = None
            finally:
                error.close()
            if not isinstance(code, str) or not re.fullmatch(r'[A-Za-z0-9_]{1,50}', code):
                code = 'API_ERROR'
            raise ApiError(description, error.code, code) from None
        except (URLError, TimeoutError, OSError) as error:
            proxy = re.search(r'Tunnel connection failed: (\d{3})\b', str(getattr(error, 'reason', '')))
            if proxy:
                raise AcceptanceError(f'{description} was blocked by the network proxy (HTTP {proxy[1]}).') from None
            raise AcceptanceError(f'{description} could not reach the API ({type(error).__name__}).') from None
        try:
            return json.loads(data) if data else None
        except ValueError:
            raise AcceptanceError(f'{description} returned invalid JSON.') from None

    def rpc(self, name, params, token=None):
        return self.request(f'/rest/v1/rpc/{name}', body=params, token=token, description=name)

    def rows(self, table, filters, token=None):
        return self.request(f'/rest/v1/{table}?{urlencode(filters)}', token=token, description=f'Read {table}')

    def sign_in(self, account):
        prefix = f'BAKERY_QA_{account}'
        email = input_secret(f'{prefix}_EMAIL').strip()
        password = input_secret(f'{prefix}_PASSWORD')
        data = self.request('/auth/v1/token?grant_type=password', body={'email': email, 'password': password},
                            description=f'Sign in as {account.lower().replace("_", " ")}')
        check(isinstance(data, dict) and isinstance(data.get('user'), dict), 'Auth did not return a user.')
        user = data['user']
        token = data.get('access_token')
        check(isinstance(token, str) and re.fullmatch(r'[\w-]+\.[\w-]+\.[\w-]+', token, re.ASCII)
              and user.get('email_confirmed_at'), 'Use an already confirmed test account.')
        return (uuid_value(user.get('id'), 'Auth user ID'), token)


def denied(operation, *, authenticated=True):
    try:
        operation()
    except ApiError as error:
        if authenticated and error.status == 403 and error.code == '42501':
            return
        if not authenticated and error.status in (401, 403):
            return
        raise
    raise AcceptanceError('An unauthorized request unexpectedly succeeded.')


def one(rows, label):
    check(isinstance(rows, list) and len(rows) == 1, f'Expected one {label}.')
    return rows[0]


class AcceptanceRun:
    def __init__(self, api, product_id, address_id):
        self.api = api
        self.product_id = product_id
        self.address_id = address_id
        self.marker = f'qa-accept-{uuid4().hex[:12]}'
        self.attempts = []
        self.generated_product = None

    def preflight(self, prepare=False):
        denied(lambda: self.api.rows('orders', {'select': 'id', 'limit': '1'}), authenticated=False)
        self.customer_id, self.customer = self.api.sign_in('CUSTOMER')
        other_id, self.other = self.api.sign_in('OTHER_CUSTOMER')
        self.staff_id, self.staff = self.api.sign_in('STAFF')
        check(len({self.customer_id, other_id, self.staff_id}) == 3, 'Use three separate test accounts.')
        for token, staff in ((self.customer, False), (self.other, False), (self.staff, True)):
            check(self.api.rpc('is_admin', {}, token) is staff, 'The test accounts have unexpected staff privileges.')
        denied(lambda: self.api.rpc('list_orders', {'p_all': True}, self.customer))
        denied(lambda: self.api.rpc('update_order', {'p_id': str(uuid4()), 'p_status': 'confirmed'}, self.customer))

        settings = self.api.rpc('get_storefront_settings', {})
        check(settings.get('accepting_orders') is True, 'Staging checkout is paused.')
        push = self.api.rpc('bakery_push_preferences', {'p_installation': str(uuid4())}, self.customer)
        check(push.get('available') is False, 'Pause staging order push before this cash-only acceptance run.')
        check(self.api.rpc('razorpay_enabled', {}, self.staff) is False,
              'Keep staging Razorpay disabled for cash-only acceptance.')

        if prepare:
            self.prepare_fixture()
        self.product = self.catalogue_fixture(self.staff)
        customer_item = self.catalogue_fixture(self.customer)
        check(self.product.get('cost', 0) > 0 and customer_item.get('cost') == 0,
              'The fixture must have a positive staff unit cost which customers cannot read.')
        self.price = self.product['price']
        check(type(self.price) is int and self.price > 0, 'Use a fixture with a positive integer price.')

        address_filter = {'select': 'id,user_id,zone_id,label', 'id': f'eq.{self.address_id}'}
        address = one(self.api.rows('customer_addresses', address_filter, self.customer), 'saved fixture address')
        check(address['user_id'] == self.customer_id and address['label'].startswith(FIXTURE_PREFIX),
              f'Use a synthetic address owned by the primary customer with label prefix {FIXTURE_PREFIX!r}.')
        check(self.api.rows('customer_addresses', address_filter, self.other) == [],
              'The second customer can access the first customer’s address.')
        zone_id = uuid_value(address.get('zone_id'), 'Fixture zone ID')
        zone = one(self.api.rows('delivery_zones', {
            'select': 'id,minimum,fee,active,preorder_only,free_delivery_threshold', 'id': f'eq.{zone_id}',
        }, self.customer), 'delivery zone')
        check(zone['active'] is True and zone['preorder_only'] is False, 'Use an active regular COD delivery zone.')
        self.delivery_quantity = max(1, (zone['minimum'] + self.price - 1) // self.price)
        check(self.delivery_quantity <= 20, 'The saved zone requires more than 20 fixture units for delivery.')
        self.initial_stock = self.product['stock']
        self.check_stock(self.initial_stock)
        check(self.initial_stock >= self.delivery_quantity + 2, 'The fixture has insufficient unexpired units.')

        delivery_subtotal = self.price * self.delivery_quantity
        threshold = zone['free_delivery_threshold']
        self.delivery_fee = 0 if threshold is not None and delivery_subtotal >= threshold else zone['fee']
        self.quote(self.customer, self.basket('pickup', 'pickup'), 1, 0)
        self.quote(self.customer, self.basket('delivery', 'delivery', self.delivery_quantity),
                   self.delivery_quantity, self.delivery_fee)
        counter = self.basket('counter', 'counter')
        self.quote(self.staff, counter, 1, 0)
        denied(lambda: self.api.rpc('quote_order', {'p_request': counter}, self.customer))

    def prepare_fixture(self):
        zone_id = uuid_value(os.environ.get('BAKERY_QA_ZONE_ID', '30000000-0000-0000-0000-000000000001'),
                             'BAKERY_QA_ZONE_ID')
        zone = one(self.api.rows('delivery_zones', {
            'select': 'id,minimum,active,preorder_only', 'id': f'eq.{zone_id}',
        }, self.customer), 'fixture delivery zone')
        check(zone['active'] is True and zone['preorder_only'] is False,
              'Choose an active regular delivery zone for the synthetic address.')
        category = one(self.api.rows('categories', {'select': 'id', 'order': 'id', 'limit': '1'},
                                     self.staff), 'available fixture category')
        self.product_id, self.address_id = str(uuid4()), str(uuid4())
        price = max(10000, (zone['minimum'] + 4) // 5)
        self.api.request('/rest/v1/customer_addresses', body={
            'id': self.address_id, 'user_id': self.customer_id, 'zone_id': zone_id,
            'label': f'{FIXTURE_PREFIX}{self.marker}',
            'line': os.environ.get('BAKERY_QA_ADDRESS_LINE', 'QA Test Only, Udhna Gam, Surat'),
            'phone': '9000000001',
        }, token=self.customer, description='Save synthetic address')
        self.generated_product = {
            'id': self.product_id, 'category_id': category['id'], 'name': f'{FIXTURE_PREFIX}{self.marker}',
            'price': price, 'mrp': price, 'cost': price // 2, 'active': True,
            'description': 'Staging checkout fixture. Do not fulfil physically.',
        }
        print(f'Temporary staging fixture product {self.product_id}.', flush=True)
        self.api.rpc('save_product', {'p_product': self.generated_product}, self.staff)
        self.api.rpc('adjust_stock', {'p_product_id': self.product_id, 'p_delta': 10,
                                     'p_reason': f'Acceptance fixture {self.marker}'}, self.staff)

    def archive_fixture(self):
        if self.generated_product is None:
            return True
        try:
            self.api.rpc('save_product', {'p_product': {**self.generated_product, 'active': False}}, self.staff)
        except AcceptanceError:
            print(f'Could not archive fixture product {self.product_id}. Deactivate it in the staff console.',
                  file=sys.stderr)
            return False
        print(f'Archived fixture product {self.product_id}.', flush=True)
        return True

    def basket(self, name, fulfillment, quantity=1):
        request = {
            'request_id': f'{self.marker}-{name}', 'fulfillment': fulfillment, 'payment': 'cash',
            'items': {self.product_id: quantity}, 'instructions': f'{self.marker}: QA test only. Do not fulfil physically.',
        }
        if fulfillment == 'delivery':
            request['address_id'] = self.address_id
        return request

    def quote(self, token, basket, quantity, fee):
        quote = self.api.rpc('quote_order', {'p_request': basket}, token)
        check(quote == {'subtotal': self.price * quantity, 'delivery': fee, 'discount': 0},
              f'The {basket["fulfillment"]} server quote did not match the catalogue price and expected fee.')

    def catalogue_fixture(self, token):
        items = self.api.rpc('list_products', {'p_include_inactive': False}, token)
        item = one([row for row in items if row['id'] == self.product_id], 'active fixture product')
        check(item['active'] is True and item['name'].startswith(FIXTURE_PREFIX),
              f'Use a dedicated active fixture product with name prefix {FIXTURE_PREFIX!r}.')
        return item

    def check_stock(self, expected):
        count = self.catalogue_fixture(self.staff)['stock']
        batches = self.api.rpc('list_shop_inventory_batches', {'p_product_id': self.product_id}, self.staff)
        check(isinstance(count, int) and count == expected
              and count == sum(batch['quantity'] for batch in batches if batch['expired'] is False),
              f'Expected {expected} fixture units across unexpired batches, but the inventory did not match.')

    def place(self, token, user_id, basket, quantity, fee, *, paid=False):
        self.attempts.append((basket['request_id'], basket['fulfillment'], user_id))
        order = self.api.rpc('place_order', {'p_request': basket}, token)
        order_id = uuid_value(order.get('id'), 'Order ID')
        check(order['quote'] == {'subtotal': self.price * quantity, 'delivery': fee, 'discount': 0}
              and order['payment'] == 'cash' and order['paid'] is paid
              and order['fulfillment'] == basket['fulfillment']
              and order['status'] == ('delivered' if paid else 'placed'),
              'The saved order did not match the approved fixture basket.')
        line = one(order['lines'], 'order item')
        check(line['product_id'] == self.product_id and line['quantity'] == quantity
              and line['unit_price'] == self.price and line['unit_cost'] == (self.product['cost'] if paid else 0),
              'The order item did not match the fixture price, quantity or authorized cost.')
        print(f'{basket["request_id"]} order {order_id}', flush=True)
        return order_id

    def order_row(self, order_id, token):
        return self.api.rows('orders', {
            'select': 'id,status,payment,paid,total', 'id': f'eq.{order_id}',
        }, token)

    def verify_customer_order(self, order_id, statuses, total):
        own_history = self.api.rpc('list_orders', {'p_all': False}, self.customer)
        order = one([row for row in own_history if row['id'] == order_id], 'customer order')
        check([event['status'] for event in order['history']] == statuses, 'Customer tracking did not show the expected history.')
        record = one(self.order_row(order_id, self.customer), 'customer settlement record')
        check(record['payment'] == 'cash' and record['paid'] is True and record['total'] == total,
              'Customer cash collection or total did not match.')
        check(self.order_row(order_id, self.other) == [], 'The second customer can access a different customer order.')

    def update(self, order_id, statuses):
        for status in statuses:
            self.api.rpc('update_order', {'p_id': order_id, 'p_status': status}, self.staff)

    def settle(self, order_id):
        self.api.rpc('mark_paid', {'p_id': order_id}, self.staff)

    def check_movements(self, order_id, quantity, *, cancelled=False):
        history = self.api.rpc('list_inventory_movements', {'p_product_id': self.product_id}, self.staff)
        movements = [movement for movement in history if movement['order_id'] == order_id]
        debits = sum(m['delta'] for m in movements if m['kind'] == 'sale')
        restores = sum(m['delta'] for m in movements if m['kind'] == 'restore')
        check(debits == -quantity and restores == (quantity if cancelled else 0),
              'Inventory movement did not match the order or its cancellation.')

    def execute(self):
        print(f'Executing disposable cash fixtures with prefix {self.marker}.', flush=True)
        baseline = self.initial_stock
        cancelled = self.place(self.customer, self.customer_id, self.basket('cancel', 'pickup'), 1, 0)
        self.check_stock(baseline - 1)
        self.update(cancelled, ('cancelled',))
        self.check_stock(baseline)
        self.check_movements(cancelled, 1, cancelled=True)

        pickup = self.basket('pickup', 'pickup')
        pickup_id = self.place(self.customer, self.customer_id, pickup, 1, 0)
        retried = self.api.rpc('place_order', {'p_request': pickup}, self.customer)
        check(retried.get('id') == pickup_id, 'Retry unexpectedly created another pickup order.')
        self.check_stock(baseline - 1)
        pickup_steps = ('confirmed', 'preparing', 'packed', 'ready_for_pickup', 'delivered')
        self.update(pickup_id, pickup_steps)
        self.settle(pickup_id)
        self.verify_customer_order(pickup_id, ['placed', *pickup_steps], self.price)
        self.check_movements(pickup_id, 1)

        delivery = self.basket('delivery', 'delivery', self.delivery_quantity)
        delivery_id = self.place(self.customer, self.customer_id, delivery, self.delivery_quantity, self.delivery_fee)
        prep_steps = ('confirmed', 'preparing', 'packed')
        self.update(delivery_id, prep_steps)
        self.api.rpc('dispatch_manual_deliveries', {
            'p_order_ids': [delivery_id], 'p_rider': 'QA Acceptance rider', 'p_reference': self.marker,
        }, self.staff)
        self.api.rpc('complete_manual_delivery', {'p_order_id': delivery_id, 'p_proof_method': 'recipient'}, self.staff)
        self.settle(delivery_id)
        self.verify_customer_order(delivery_id, ['placed', *prep_steps, 'out_for_delivery', 'delivered'],
                                   self.price * self.delivery_quantity + self.delivery_fee)
        delivery_log = self.api.rpc('list_delivery_operations', {}, self.staff)
        check(any(proof['order_id'] == delivery_id and proof['proof_method'] == 'recipient'
                  and proof.get('proof_recorded_at') for proof in delivery_log['proofs']),
              'Staff proof of delivery was not recorded.')
        self.check_movements(delivery_id, self.delivery_quantity)

        counter_id = self.place(self.staff, self.staff_id, self.basket('counter', 'counter'), 1, 0, paid=True)
        check(self.order_row(counter_id, self.customer) == [] and self.order_row(counter_id, self.other) == [],
              'A customer can read a staff-only counter sale.')
        self.check_movements(counter_id, 1)
        self.check_stock(baseline - self.delivery_quantity - 2)
        print('Passed cash pickup, COD, role isolation, staff fulfillment, counter billing and batch stock checks.')

    def cancel_open_fixtures(self):
        for request_id, fulfillment, creator in self.attempts:
            try:
                matches = self.api.rows('orders', {
                    'select': 'id,status,payment,paid,fulfillment', 'request_id': f'eq.{request_id}',
                    'created_by': f'eq.{creator}',
                }, self.staff)
                if not matches:
                    continue
                order = one(matches, 'recovery order')
                if (order['status'] in OPEN_STATUSES and order['fulfillment'] == fulfillment
                        and order['payment'] == 'cash' and order['paid'] is False):
                    self.update(uuid_value(order['id'], 'Recovery order ID'), ('cancelled',))
                    print(f'Cancelled open fixture {request_id}.', file=sys.stderr)
            except AcceptanceError:
                print(f'Check whether fixture {request_id} still needs cancellation.', file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--execute', action='store_true', help='Create marked cash test records and consume fixture stock.')
    parser.add_argument('--prepare', action='store_true', help='Create a synthetic address and a temporary fixture product for --execute.')
    parser.add_argument('--local', action='store_true', help='Use a disposable loopback Supabase instance.')
    args = parser.parse_args()
    if args.prepare and not args.execute:
        parser.error('--prepare requires --execute')
    run = None
    result = 0
    try:
        url = target(args.local)
        key = os.environ.get('SUPABASE_PUBLISHABLE_KEY', '').strip()
        check(re.fullmatch(r'sb_publishable_[A-Za-z0-9_-]+', key), 'Provide a Supabase publishable key.')
        product = None if args.prepare else uuid_value(os.environ.get('BAKERY_QA_PRODUCT_ID'), 'BAKERY_QA_PRODUCT_ID')
        address = None if args.prepare else uuid_value(os.environ.get('BAKERY_QA_ADDRESS_ID'), 'BAKERY_QA_ADDRESS_ID')
        run = AcceptanceRun(Api(url, key), product, address)
        run.preflight(prepare=args.prepare)
        print('Preflight passed. Test accounts, fixtures, public pricing and cash-only settings are ready.')
        if args.execute:
            run.execute()
    except (AcceptanceError, KeyboardInterrupt, EOFError) as error:
        print(f'Acceptance stopped. {error or "Interrupted."}', file=sys.stderr)
        result = 1
        if run and run.attempts:
            run.cancel_open_fixtures()
            print(f'Review retained fixture orders with prefix {run.marker}.', file=sys.stderr)
    finally:
        if run and not run.archive_fixture():
            result = 1
    return result


if __name__ == '__main__':
    sys.exit(main())
