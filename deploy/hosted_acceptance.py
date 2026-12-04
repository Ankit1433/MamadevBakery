#!/usr/bin/env python3
"""Verify the existing staging project with environment-only test credentials."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import os
from pathlib import Path
import re
import sys
from uuid import uuid4
from zoneinfo import ZoneInfo

from staging_acceptance import AcceptanceError, AcceptanceRun, Api, ApiError, check, denied, target, uuid_value
from hosted_customer_growth import run_customer_growth


ACCOUNTS = {
    'CUSTOMER_1': None, 'CUSTOMER_2': None, 'OWNER': 'owner',
    'CASHIER': 'cashier', 'INVENTORY': 'inventory',
}
REVIEW_CASES = {
    'C-05': ('Registration and email confirmation',
             'A dedicated customer signs up and confirms access using the approved test inbox.'),
    'C-06': ('Customer search, cart, locale and repeat orders',
             'Flutter renders search, cart, checkout and repeat orders in English, Gujarati and Hindi.'),
    'S-06': ('Simple staff mode and fast checkout',
             'Owner and cashier see only permitted actions. Shortcuts, held sale and recent receipts work.'),
    'S-07': ('Mixed tender, Udhar and store credit',
             'Each amount is posted once, cash change is exact, and accounts reconcile.'),
    'S-08': ('Item returns, exchanges and receipts',
             'Stock, returns and each original tender reconcile with the signed-in role and receipt.'),
    'I-03': ('Barcode, stock, purchase and supplier workflow',
             'New fixture SKU and barcode are unique. Partial receipts, batches and supplier entries reconcile.'),
    'I-04': ('Inventory audit, customer balance, expenses and daily closing',
             'Reviewed adjustments and ledgers agree with the exact Surat day and fixture amounts.'),
    'U-01': ('Hosted Flutter browser walkthrough',
             'Sanitized screenshots and results cover major screens, loading, errors and slow networks.'),
    'U-02': ('Android emulator and physical device walkthrough',
             'Test update integrity, language, TalkBack, slow network, scanner, printer and reconnect.'),
}


class HostedApi(Api):
    def sign_in(self, account):
        key = {'CUSTOMER': 'CUSTOMER_1', 'OTHER_CUSTOMER': 'CUSTOMER_2', 'STAFF': 'OWNER'}.get(account, account)
        email = os.environ[f'TEST_{key}_EMAIL'].strip()
        password = os.environ[f'TEST_{key}_PASSWORD']
        response = self.request(
            '/auth/v1/token?grant_type=password',
            body={'email': email, 'password': password},
            description=f'Sign in as dedicated {key}',
        )
        check(isinstance(response, dict), 'Authentication response was invalid.')
        token, user = response.get('access_token'), response.get('user')
        check(isinstance(token, str) and re.fullmatch(r'[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+', token)
              and isinstance(user, dict) and user.get('email_confirmed_at'),
              'Authentication did not return a confirmed session.')
        return uuid_value(user.get('id'), 'Test account ID'), token


class Report:
    def __init__(self):
        self.rows = []

    def record(self, test_id, title, expected, actual, status):
        self.rows.append((test_id, title, expected, actual, status))

    def attempt(self, test_id, title, expected, operation):
        try:
            actual = operation()
        except ApiError as error:
            state = 'Blocked' if error.code in {'PGRST202', '42883'} else 'Fail'
            self.record(test_id, title, expected, str(error), state)
            return False
        except (AcceptanceError, KeyError, TypeError, ValueError) as error:
            actual = str(error) if isinstance(error, AcceptanceError) else 'API response did not match the expected schema.'
            self.record(test_id, title, expected, actual, 'Fail')
            return False
        self.record(test_id, title, expected, actual, 'Pass')
        return True

    def markdown(self):
        lines = [
            '# Mamadev Bakery v1.4 hosted acceptance',
            '',
            f"Run time in Surat: {datetime.now(ZoneInfo('Asia/Kolkata')):%Y-%m-%d %H:%M %Z}",
            '',
            'Screenshots are recorded separately after a signed-in workflow is reproduced. This API report contains no customer data, account identifiers or tokens.',
            '',
            '| ID | Case | Expected | Actual | Status |',
            '| --- | --- | --- | --- | --- |',
        ]
        for row in self.rows:
            lines.append('| ' + ' | '.join(str(cell).replace('|', '&#124;').replace('\n', ' ') for cell in row) + ' |')
        return '\n'.join(lines) + '\n'


def authenticate(api, role):
    try:
        return api.sign_in(role), None
    except AcceptanceError as error:
        return None, str(error)


def verify_access(api, report, sessions):
    def security(test_id, subject, title, expected, action):
        if subject not in sessions:
            report.record(test_id, title, expected, 'Dedicated authenticated session unavailable.', 'Blocked')
            return
        report.attempt(test_id, title, expected, lambda: action(sessions[subject][1]))

    def catalogue(token):
        items = api.rpc('list_products', {'p_include_inactive': False}, token)
        check(isinstance(items, list) and all(row.get('active', True) is True and row.get('cost', 0) == 0
                                               for row in items), 'Customer catalogue exposed restricted product information.')
        return 'Customer catalogue returned active products with restricted cost omitted.'

    def staff_access():
        actual = {role: api.rpc('staff_access', {}, sessions[role][1]) for role in ACCOUNTS}
        for role, expected in ACCOUNTS.items():
            access = actual[role]
            observed = access.get('role') if isinstance(access, dict) else None
            check(observed == expected, f'{role} has unexpected staff access.')
        return 'Two customer accounts and the three dedicated staff roles match.'

    if len(sessions) == len(ACCOUNTS):
        report.attempt('P-02', 'Five account role assignments', 'Exact customer, owner, cashier and inventory permissions.', staff_access)
    else:
        report.record('P-02', 'Five account role assignments', 'Exact customer, owner, cashier and inventory permissions.',
                      'One or more dedicated sessions unavailable.', 'Blocked')

    security('C-01', 'CUSTOMER_1', 'Customer catalogue visibility', 'Active products without private costs.', catalogue)

    def decline(name, params, token):
        denied(lambda: api.rpc(name, params, token))
        return 'Server denied with SQLSTATE 42501.'

    security('P-03', 'CUSTOMER_1', 'Customer denied staff orders', 'Staff order list denies customer access.',
             lambda token: decline('list_orders', {'p_all': True}, token))
    security('P-04', 'CASHIER', 'Cashier denied owner management', 'Staff management denies cashier access.',
             lambda token: decline('list_staff_accounts', {}, token))
    security('P-05', 'INVENTORY', 'Inventory denied cash close', 'Cash day report denies inventory access.',
             lambda token: decline('get_shop_cash_day', {'p_day': '2120-01-01'}, token))
    security('P-06', 'CASHIER', 'Cashier cannot elevate permissions', 'Role assignment denies cashier access before looking up the test-only identity.',
             lambda token: decline('set_staff_account', {
                 'p_email': 'absent-v14-acceptance-target@example.invalid', 'p_role': 'owner', 'p_active': True,
             }, token))
    security('P-07', 'INVENTORY', 'Inventory cannot elevate permissions', 'Role assignment denies inventory access before looking up the test-only identity.',
             lambda token: decline('set_staff_account', {
                 'p_email': 'absent-v14-acceptance-target@example.invalid', 'p_role': 'owner', 'p_active': True,
             }, token))


class CashFixtureRun(AcceptanceRun):
    def __init__(self, api, sessions):
        super().__init__(api, None, None)
        self.sessions = sessions

    def sign_in_from_existing_sessions(self):
        self.customer_id, self.customer = self.sessions['CUSTOMER_1']
        _, self.other = self.sessions['CUSTOMER_2']
        self.staff_id, self.staff = self.sessions['OWNER']

    def clean(self):
        self.cancel_open_fixtures()
        archived = self.archive_fixture()
        for request_id, _, creator in self.attempts:
            records = self.api.rows('orders', {
                'select': 'status', 'request_id': f'eq.{request_id}', 'created_by': f'eq.{creator}',
            }, self.staff)
            check(all(row['status'] in {'cancelled', 'delivered', 'refunded'} for row in records),
                  'A marked test order still needs cleanup.')
        if self.address_id:
            self.api.request(
                f'/rest/v1/customer_addresses?id=eq.{self.address_id}&user_id=eq.{self.customer_id}',
                token=self.customer, method='DELETE', description='Remove synthetic address',
            )
            check(self.api.rows('customer_addresses', {
                'select': 'id', 'id': f'eq.{self.address_id}',
            }, self.customer) == [], 'The synthetic address still exists.')
        return archived


def cash_acceptance(api, report, sessions, enabled):
    cases = [
        ('C-02', 'Cash pickup, cancellation and retry'),
        ('C-03', 'Cash on delivery and staff fulfillment'),
        ('C-04', 'Cross-customer address and order isolation'),
        ('S-01', 'Paid cash counter sale and stock movements'),
        ('P-08', 'Server pricing and duplicate cash submission'),
    ]
    expected = 'Owner-visible ledger and stock agree with the marked synthetic quantities and payment.'
    if not enabled or not {'CUSTOMER_1', 'CUSTOMER_2', 'OWNER'}.issubset(sessions):
        actual = 'Cash fixture execution is waiting for dedicated account sessions and explicit fixture execution.'
        for test_id, title in cases:
            report.record(test_id, title, expected, actual, 'Blocked')
        return

    class ReusedSessionsApi(HostedApi):
        def sign_in(self, account):
            key = {'CUSTOMER': 'CUSTOMER_1', 'OTHER_CUSTOMER': 'CUSTOMER_2', 'STAFF': 'OWNER'}[account]
            return sessions[key]

    run = CashFixtureRun(ReusedSessionsApi(api.url, api.key), sessions)
    run.sign_in_from_existing_sessions()
    try:
        run.preflight(prepare=True)
        forged = {**run.basket('forged-price', 'pickup'), 'price': 1, 'total': 1}
        run.quote(run.customer, forged, 1, 0)
        run.execute()
        for test_id, title in cases:
            report.record(test_id, title, expected,
                          'Synthetic order, server price, RLS and inventory checks passed.', 'Pass')
    except AcceptanceError as error:
        for test_id, title in cases:
            report.record(test_id, title, expected, f'Fixture series stopped at {error}', 'Fail')
    finally:
        report.attempt('P-09', 'Synthetic fixture cleanup', 'Cancel open orders, archive the product and remove the address.',
                       lambda: finish_cleanup(run))


def finish_cleanup(run):
    check(run.clean(), 'Could not archive the fixture product.')
    return 'Open orders are closed, the product is archived, and the address is removed. Completed records remain for reconciliation.'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--report', type=Path)
    parser.add_argument('--local', action='store_true', help='Use an isolated loopback Supabase project.')
    parser.add_argument('--execute-cash', action='store_true', help='Create identifiable fixtures and run cash order mutations.')
    parser.add_argument('--execute-growth', action='store_true', help='Run explicitly configured, marked growth fixtures.')
    args = parser.parse_args()
    report = Report()
    expected = 'The approved staging Auth HTTPS endpoint responds.'
    api = None
    try:
        url = target(args.local)
        key = os.environ.get('SUPABASE_PUBLISHABLE_KEY', '').strip()
        check(re.fullmatch(r'sb_publishable_[A-Za-z0-9_-]+', key), 'Supply the project publishable key in the environment.')
        api = HostedApi(url, key)
        api.request('/auth/v1/health', description='Reach approved staging Auth')
        report.record('P-01', 'Staging connection', expected, 'Auth health endpoint responded.', 'Pass')
    except AcceptanceError as error:
        report.record('P-01', 'Staging connection', expected, str(error), 'Blocked')
        api = None

    if api:
        def anonymous_orders():
            denied(lambda: api.rows('orders', {'select': 'id', 'limit': '0'}), authenticated=False)
            return 'The API denied anonymous access before delivering order data.'

        report.attempt('P-10', 'Anonymous order isolation', 'Anonymous callers cannot query order records.', anonymous_orders)

    sessions = {}
    with ThreadPoolExecutor(max_workers=len(ACCOUNTS)) as executor:
        pending = {}
        for account in ACCOUNTS:
            missing = [f'TEST_{account}_{key}' for key in ('EMAIL', 'PASSWORD') if not os.environ.get(f'TEST_{account}_{key}')]
            if missing or api is None:
                actual = ('Missing secure bindings ' + ', '.join(missing)) if missing else 'Staging HTTPS unavailable.'
                report.record(f'A-{account}', f'{account} authentication', 'Dedicated confirmed account signs in.', actual, 'Blocked')
            else:
                pending[account] = executor.submit(authenticate, api, account)
        for account, future in pending.items():
            session, error = future.result()
            if session:
                sessions[account] = session
            report.record(f'A-{account}', f'{account} authentication', 'Dedicated confirmed account signs in.',
                          error or 'Confirmed account signed in.', 'Fail' if error else 'Pass')

    unique = len({session[0] for session in sessions.values()}) == len(sessions)
    if not unique:
        report.record('P-00', 'Dedicated account uniqueness', 'Every role uses its own identity.',
                      'The supplied roles share an identity.', 'Fail')
        sessions.clear()
    verify_access(api, report, sessions)
    cash_acceptance(api, report, sessions, args.execute_cash)
    run_customer_growth(api, report, sessions, execute_fixtures=args.execute_growth)
    for test_id, (title, expected) in REVIEW_CASES.items():
        report.record(test_id, title, expected,
                      'Dedicated hosted workflow or physical evidence has not been recorded.', 'Blocked')
    content = report.markdown()
    if args.report:
        args.report.write_text(content, encoding='utf-8')
    else:
        print(content, end='')
    return int(any(row[-1] != 'Pass' for row in report.rows))


if __name__ == '__main__':
    sys.exit(main())
