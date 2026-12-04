#!/usr/bin/env python3
"""Sign in to the approved staging project from the reviewed local Web build."""

import argparse
from dataclasses import dataclass
import os
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from playwright.sync_api import Error as BrowserError, sync_playwright

STAGING = "https://xioavpiakcvwxumpwvoe.supabase.co"
FETCH_TIMEOUT_MS = 15000
AUTH_TIMEOUT_MS = 18000
UI_TIMEOUT_MS = 12000
PROFILE_TIMEOUT_MS = 18000
ROLE_CASES = {
    "CUSTOMER_1": None,
    "CUSTOMER_2": None,
    "OWNER": "owner",
    "CASHIER": "cashier",
    "INVENTORY": "inventory",
}
READ_RPC = frozenset({
    "get_growth_retention",
    "get_my_store_credit",
    "get_storefront_settings",
    "growth_flags",
    "is_admin",
    "list_products",
    "my_growth_cart_reminders",
    "staff_access",
})


@dataclass(frozen=True, repr=False)
class Account:
    alias: str
    role: str | None
    email: str
    password: str


def account_inputs():
    accounts, missing = [], []
    for alias, role in ROLE_CASES.items():
        email = os.environ.pop(f"TEST_{alias}_EMAIL", "").strip()
        password = os.environ.pop(f"TEST_{alias}_PASSWORD", "")
        if email and password:
            accounts.append(Account(alias, role, email, password))
        else:
            missing.append(alias)
    return accounts, missing


def loopback_origin(raw):
    parsed = urlsplit(raw)
    if (parsed.scheme != "http" or parsed.hostname != "127.0.0.1"
            or parsed.port is None or parsed.username is not None
            or parsed.path not in ("", "/") or parsed.query or parsed.fragment):
        raise ValueError("Provide http://127.0.0.1:PORT for the reviewed Web build.")
    return f"http://127.0.0.1:{parsed.port}"


def current_proxy():
    value = os.environ.get("HTTPS_PROXY") or os.environ.get("HTTP_PROXY")
    if not value:
        return None
    parsed = urlsplit(value)
    proxy = {
        "server": f"{parsed.scheme}://{parsed.hostname}:{parsed.port}",
        "bypass": "localhost,127.0.0.1",
    }
    if parsed.username is not None:
        proxy["username"] = parsed.username
    if parsed.password is not None:
        proxy["password"] = parsed.password
    return proxy


def is_password_request(url):
    parsed = urlsplit(url)
    return (
        f"{parsed.scheme}://{parsed.netloc}" == STAGING
        and parsed.path == "/auth/v1/token"
        and parse_qs(parsed.query) == {"grant_type": ["password"]}
    )


class StagingScope:
    def __init__(self, local, account):
        self.local = local
        self.account = account
        self.catalogue_requested = False
        self.auth_submitted = False
        self.auth_matches = False
        self.auth_status = None
        self.auth_confirmed = False
        self.role_checked = False
        self.role = None

    def _observe(self, url, status, payload):
        if is_password_request(url):
            self.auth_status = status
            user = payload.get("user") if isinstance(payload, dict) else None
            self.auth_confirmed = bool(
                isinstance(user, dict) and user.get("id") and user.get("email_confirmed_at")
            )
        elif 200 <= status < 300:
            self.role_checked = True
            role = payload.get("role") if isinstance(payload, dict) else None
            self.role = role if role in ROLE_CASES.values() else None

    def _send(self, route):
        # Do not give Chromium a redirect target carrying a password or token.
        try:
            response = route.fetch(max_redirects=0, timeout=FETCH_TIMEOUT_MS)
        except BrowserError:
            route.abort()
            return
        if 300 <= response.status < 400:
            route.abort()
            return
        url = route.request.url
        if is_password_request(url) or urlsplit(url).path == "/rest/v1/rpc/staff_access":
            try:
                payload = response.json() if response.ok else None
            except (ValueError, BrowserError):
                payload = None
            self._observe(url, response.status, payload)
        route.fulfill(response=response)

    def route(self, route):
        request = route.request
        parsed = urlsplit(request.url)
        origin = f"{parsed.scheme}://{parsed.netloc}"
        if origin == self.local and request.method in {"GET", "HEAD"}:
            route.continue_()
            return
        if origin != STAGING or request.is_navigation_request():
            route.abort()
            return
        path = parsed.path
        if request.method == "OPTIONS":
            route.continue_()
        elif request.method == "POST" and is_password_request(request.url):
            self.auth_submitted = True
            try:
                payload = request.post_data_json
            except (ValueError, BrowserError):
                payload = None
            self.auth_matches = (
                isinstance(payload, dict) and payload.get("email") == self.account.email
                and payload.get("password") == self.account.password
            )
            if self.auth_matches:
                self._send(route)
            else:
                route.abort()
        elif path.startswith("/rest/v1/rpc/") and path.removeprefix("/rest/v1/rpc/") in READ_RPC:
            if request.method in {"GET", "POST"}:
                if path == "/rest/v1/rpc/get_storefront_settings":
                    self.catalogue_requested = True
                self._send(route)
            else:
                route.abort()
        elif request.method == "GET" and (
            path in {"/rest/v1/profiles", "/rest/v1/categories"}
            or path.startswith("/storage/v1/object/public/")
            or path == "/auth/v1/user"
        ):
            self._send(route)
        else:
            route.abort()


def enable_semantics(page):
    page.locator("flutter-view").wait_for()
    placeholder = page.locator("flt-semantics-placeholder")
    if placeholder.count():
        placeholder.evaluate("(element) => element.click()")


def enter(page, field, value):
    page.get_by_role("textbox", name=field, exact=True).click()
    # Flutter exposes a semantics proxy and moves focus to its real editor.
    # Fill the focused editor so the obscured password reaches the Dart field.
    selector = (
        'input:focus[type="password"]' if field == "Password"
        else 'input:focus:is([type="text"], [type="email"])'
    )
    page.locator(selector).fill(value)


def safe_evidence(page, label, evidence_dir, name):
    if evidence_dir is None:
        return ""
    box = label.bounding_box(timeout=1000)
    if box is None or not (8 <= box["height"] <= 32 and 16 <= box["width"] <= 300):
        return ""
    required = ("x", "y", "width", "height")
    evidence = evidence_dir / f"{name}.png"
    page.screenshot(path=evidence, clip={value: box[value] for value in required})
    return evidence.name


def check_account(browser, origin, account, evidence_dir):
    scope = StagingScope(origin, account)
    context = browser.new_context(
        viewport={"width": 1440, "height": 1100},
        service_workers="block",
        accept_downloads=False,
    )
    context.route("**/*", scope.route)
    # An unconnected route mocks the socket locally. Closing it synchronously
    # from this callback can deadlock while Playwright is setting up the route.
    context.route_web_socket("**/*", lambda _socket: None)
    page = context.new_page()
    page.set_default_timeout(UI_TIMEOUT_MS)
    step = "reviewed Web sign-in screen"
    try:
        page.goto(origin + "/#/profile", wait_until="domcontentloaded")
        enable_semantics(page)
        sign_in = page.get_by_role("button", name="Sign in", exact=True)
        sign_in.wait_for()
        if not scope.catalogue_requested:
            return "Blocked", "The Web build did not address the approved staging project.", ""
        step = "enter dedicated sign-in credentials"
        enter(page, "Email", account.email)
        enter(page, "Password", account.password)
        step = "staging authentication"
        with page.expect_response(
            lambda entry: is_password_request(entry.url) and entry.request.method == "POST",
            timeout=AUTH_TIMEOUT_MS,
        ):
            sign_in.click()
        if scope.auth_status is None:
            return "Blocked", "The approved authentication response was unavailable.", ""
        if not 200 <= scope.auth_status < 300:
            return "Fail", f"Staging authentication returned HTTP {scope.auth_status}.", ""
        if not scope.auth_confirmed:
            return "Fail", "Staging did not sign in the supplied confirmed identity.", ""

        # The Auth response arrives before Flutter hydrates the role and profile.
        step = "authenticated Flutter profile"
        page.get_by_role("button", name="Sign out", exact=True).wait_for(timeout=PROFILE_TIMEOUT_MS)
        if not scope.role_checked:
            return "Blocked", "Signed in through Flutter. Hosted granular role RPC is unavailable.", ""
        if scope.role != account.role:
            return "Fail", "Signed in through Flutter. Hosted staff role did not match.", ""

        step = "staff-route authorization"
        page.evaluate("() => { window.location.hash = '/admin'; }")
        page.wait_for_url(origin + "/#/admin")
        enable_semantics(page)
        denied = page.get_by_text("This account does not have staff access.", exact=True)
        if account.role is None:
            denied.wait_for()
            shot = safe_evidence(page, denied, evidence_dir, f"{account.alias.lower()}-denied")
            return "Pass", "Signed in through Flutter. The staff route denied this customer.", shot
        step = "staff menu"
        allowed_sections = {
            "owner": ("Orders", "Counter billing", "Inventory", "Store settings"),
            "cashier": ("Orders", "Counter billing"),
            "inventory": ("Inventory", "Purchases"),
        }
        denied_sections = {
            "owner": (),
            "cashier": ("Inventory", "Accounting", "Store settings"),
            "inventory": ("Counter billing", "Accounting", "Store settings"),
        }
        for name in allowed_sections[account.role]:
            page.get_by_text(name, exact=True).first.wait_for()
        for name in denied_sections[account.role]:
            if page.get_by_text(name, exact=True).first.is_visible():
                return "Fail", "The staff menu showed a restricted section.", ""
        return "Pass", "Signed in through Flutter. The server role and visible staff sections matched.", ""
    except (BrowserError, ValueError, KeyError, TypeError, AttributeError):
        # Browser diagnostics may include input values and rendered data.
        if step == "staging authentication":
            if not scope.auth_submitted:
                return "Fail", "The Flutter sign-in form did not submit a password request.", ""
            if not scope.auth_matches:
                return "Fail", "The form submitted different values and the harness withheld the request.", ""
            if scope.auth_status is None:
                return "Blocked", "The approved authentication request did not complete in time.", ""
        return "Fail", f"Browser could not complete {step}.", ""
    finally:
        context.unroute_all(behavior="ignoreErrors")
        context.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--origin", required=True, help="Loopback origin of the connected Web artifact")
    parser.add_argument("--chromium", default="/usr/bin/chromium")
    parser.add_argument("--report", type=Path)
    parser.add_argument("--evidence", type=Path, help="Optional directory for privacy-safe UI crops")
    args = parser.parse_args()
    try:
        origin = loopback_origin(args.origin)
    except ValueError as error:
        parser.error(str(error))

    os.umask(0o077)
    accounts, missing = account_inputs()
    if len({account.email.casefold() for account in accounts}) != len(accounts):
        parser.error("Dedicated browser fixture roles must have distinct emails.")
    if args.evidence:
        args.evidence.mkdir(parents=True, exist_ok=True)

    results = {
        alias: ("Blocked", "Both secure environment bindings are required.", "")
        for alias in missing
    }
    if accounts:
        try:
            with sync_playwright() as playwright:
                browser = playwright.chromium.launch(
                    executable_path=args.chromium, proxy=current_proxy(),
                )
                for account in accounts:
                    results[account.alias] = check_account(browser, origin, account, args.evidence)
                browser.close()
        except BrowserError:
            for account in accounts:
                results.setdefault(account.alias, ("Blocked", "Chromium could not start or ended early.", ""))
    report = [
        "# Hosted Flutter browser read-only smoke",
        "",
        "| Test identity | Expected | Actual | Status | Evidence |",
        "| --- | --- | --- | --- | --- |",
    ]
    for alias, role in ROLE_CASES.items():
        status, actual, evidence = results[alias]
        expected = f"Confirmed sign-in and correct {role} staff menu." if role else "Confirmed sign-in and staff route denial."
        report.append(f"| {alias} | {expected} | {actual} | {status} | {evidence} |")
    text = "\n".join(report) + "\n"
    if args.report:
        args.report.write_text(text, encoding="utf-8")
    else:
        print(text, end="")
    return int(any(result[0] != "Pass" for result in results.values()))


if __name__ == "__main__":
    raise SystemExit(main())
