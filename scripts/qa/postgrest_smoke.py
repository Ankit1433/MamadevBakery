"""Exercise API grants against the disposable database created by db-docker.sh."""

import base64
import hashlib
import hmac
import json
import os
import sys
import time
import urllib.error
import urllib.request


BUYER = "90000000-0000-0000-0000-000000000071"
OTHER = "90000000-0000-0000-0000-000000000072"
STAFF = "90000000-0000-0000-0000-000000000073"
BREAD = "20000000-0000-0000-0000-000000000001"
ZONE = "30000000-0000-0000-0000-000000000001"


def base64url(value):
    return base64.urlsafe_b64encode(value).rstrip(b"=").decode()


def token_for(subject):
    header = base64url(b'{"typ":"JWT","alg":"HS256"}')
    claims = base64url(
        json.dumps(
            {"sub": subject, "role": "authenticated", "exp": int(time.time()) + 180}
        ).encode()
    )
    signed = f"{header}.{claims}"
    secret = os.environ["BAKERY_QA_JWT_SECRET"].encode()
    signature = hmac.digest(secret, signed.encode(), hashlib.sha256)
    return f"{signed}.{base64url(signature)}"


class Api:
    def __init__(self, base_url):
        self.base_url = base_url

    def request(self, method, resource, *, token=None, body=None, prefer=None, status=200):
        headers = {"Accept": "application/json"}
        if token:
            headers["Authorization"] = f"Bearer {token}"
        if prefer:
            headers["Prefer"] = prefer
        payload = None
        if body is not None:
            headers["Content-Type"] = "application/json"
            payload = json.dumps(body).encode()
        request = urllib.request.Request(
            f"{self.base_url}/{resource}", data=payload, headers=headers, method=method
        )
        try:
            response = urllib.request.urlopen(request, timeout=3)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            data = response.read()
            if response.code != status:
                raise AssertionError(
                    f"{method} /{resource} returned {response.code}; expected {status}: "
                    f"{data[:400].decode(errors='replace')}"
                )
            return json.loads(data) if data else None

    def rpc(self, name, body, *, token=None, status=200):
        return self.request("POST", f"rpc/{name}", body=body, token=token, status=status)


def wait_for_api(api):
    for attempt in range(40):
        try:
            return api.request("GET", "categories?select=id")
        except (AssertionError, urllib.error.URLError):
            if attempt == 39:
                raise
            time.sleep(0.25)


def bread(api, token=None):
    products = api.rpc("list_products", {"p_include_inactive": False}, token=token)
    return next(product for product in products if product["id"] == BREAD)


def exercise_access(api):
    assert wait_for_api(api), "Anonymous catalogue categories must remain readable"
    assert api.request("GET", "delivery_zones?select=id,fee")
    assert api.rpc("get_storefront_settings", {})["accepting_orders"] is True
    assert bread(api)["cost"] == 0
    api.request("GET", "products?select=cost", status=401)

    buyer, other, staff = map(token_for, (BUYER, OTHER, STAFF))
    assert api.rpc("is_admin", {}, token=buyer) is False
    assert api.rpc("is_admin", {}, token=other) is False
    assert api.rpc("is_admin", {}, token=staff) is True
    assert bread(api, staff)["cost"] > 0
    api.request("GET", "products?select=cost", token=buyer, status=403)
    assert api.request("GET", "profiles?select=id,name", token=buyer) == [
        {"id": BUYER, "name": "API Buyer"}
    ]

    address = {
        "label": "Home",
        "line": "12 Udhna Gam, Surat",
        "phone": "+919000000071",
        "zone_id": ZONE,
        "user_id": BUYER,
    }
    stored = api.request(
        "POST", "customer_addresses", token=buyer, body=address,
        prefer="return=representation", status=201,
    )
    address_id = stored[0]["id"]
    updated = api.request(
        "POST", "customer_addresses", token=buyer,
        body={**address, "id": address_id, "label": "Office"},
        prefer="resolution=merge-duplicates,return=representation",
    )
    assert updated[0]["label"] == "Office"
    assert api.request("GET", "customer_addresses", token=other) == []

    starting_stock = bread(api)["stock"]
    request = {
        "address_id": address_id,
        "fulfillment": "delivery",
        "items": {BREAD: 5},
        "payment": "cash",
        "request_id": "api-smoke-delivery",
        "subtotal": 1,
        "delivery": 0,
        "discount": 22500,
    }
    quote = api.rpc("quote_order", {"p_request": request}, token=buyer)
    assert (quote["subtotal"], quote["delivery"], quote["discount"]) == (22500, 3000, 0)
    order = api.rpc("place_order", {"p_request": request}, token=buyer)
    order_id = order["id"]
    retry = api.rpc("place_order", {"p_request": request}, token=buyer)
    assert retry["id"] == order_id
    assert bread(api)["stock"] == starting_stock - 5
    row = f"orders?id=eq.{order_id}&select=id,status"
    assert api.request("GET", row, token=other) == []
    assert api.request("GET", row, token=buyer) == [{"id": order_id, "status": "placed"}]
    api.request("PATCH", row, token=buyer, body={"status": "delivered"}, status=403)
    api.rpc(
        "update_order", {"p_id": order_id, "p_status": "confirmed"}, token=buyer,
        status=403,
    )
    for state in ("confirmed", "cancelled"):
        api.rpc("update_order", {"p_id": order_id, "p_status": state}, token=staff, status=204)
    assert api.request("GET", row, token=buyer) == [{"id": order_id, "status": "cancelled"}]
    assert bread(api)["stock"] == starting_stock
    api.request("DELETE", f"customer_addresses?id=eq.{address_id}", token=buyer, status=204)
    assert api.request("GET", "customer_addresses", token=buyer) == []
    print("PostgREST smoke passed with explicit grants, buyer isolation, and staff-only fulfillment.")


if __name__ == "__main__":
    exercise_access(Api(sys.argv[1]))
