#!/usr/bin/env python3
"""Sign in to the approved staging project from the reviewed local Web build."""

import argparse
from dataclasses import dataclass
import os
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from playwright.sync_api import Error as BrowserError, sync_playwright

STAGING = "https://xioavpiakcvwxumpwvoe.supabase.co"
ROLE_CASES = {
    "CUSTOMER_1": None,
    "CUSTOMER_2": None,
    "OWNER": "owner",
    "CASHIER": "cashier",
    "INVENTORY": "inventory",
}
READ_RPC = frozenset({
    "get_bakery_offer_announcements",
    "get_bakery_owner_day",
    "get_growth_retention",
    "get_my_store_credit",
    "get_storefront_settings",
    "growth_flags",
    "is_admin",
    "list_orders",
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
        self.role_checked = False
        self.role = None

    def _send(self, route):
        # Do not give Chromium a redirect target carrying a password or token.
        try:
            response = route.fetch(max_redirects=0, timeout=15000)
        except BrowserError:
            route.abort()
            return
        if 300 <= response.status < 400:
            route.abort()
            return
        if urlsplit(route.request.url).path == "/rest/v1/rpc/staff_access":
            try:
                access = response.json() if response.ok else None
            except (ValueError, BrowserError):
                access = None
            self.role_checked = response.ok
            role = access.get("role") if isinstance(access, dict) else None
            self.role = role if role in ROLE_CASES.values() else None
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
            try:
                payload = request.post_data_json
            except (ValueError, BrowserError):
                payload = None
            if (isinstance(payload, dict) and payload.get("email") == self.account.email
                    and payload.get("password") == self.account.password):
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
            path.startswith(("/rest/v1/", "/storage/v1/object/public/"))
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
    page.keyboard.insert_text(value)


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
        viewport={"width": 1440, "height": 900},
        service_workers="block",
        accept_downloads=False,
    )
    context.route("**/*", scope.route)
    context.route_web_socket("**/*", lambda socket: socket.close())
    page = context.new_page()
    page.set_default_timeout(12000)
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
        with page.expect_response(lambda entry: is_password_request(entry.url) and entry.request.method == "POST") as pending:
            sign_in.click()
        response = pending.value
        if not response.ok:
            return "Fail", f"Staging authentication returned HTTP {response.status}.", ""
        user = response.json().get("user", {})
        if (not user.get("email_confirmed_at")
                or user.get("email", "").casefold() != account.email.casefold()):
            return "Fail", "Staging did not sign in the supplied confirmed identity.", ""
        step = "staff-route authorization"
        page.goto(origin + "/#/admin", wait_until="domcontentloaded")
        enable_semantics(page)
        denied = page.get_by_text("This account does not have staff access.", exact=True)
        if account.role is None:
            denied.wait_for()
            shot = safe_evidence(page, denied, evidence_dir, f"{account.alias.lower()}-denied")
            return "Pass", "Signed in through Flutter. The staff route denied this customer.", shot
        if not scope.role_checked:
            return "Blocked", "Signed in through Flutter. Hosted granular role RPC is unavailable.", ""
        if scope.role != account.role:
            return "Fail", "Signed in through Flutter. Hosted staff role did not match.", ""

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
        return "Fail", f"Browser could not complete {step}.", ""
    finally:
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
