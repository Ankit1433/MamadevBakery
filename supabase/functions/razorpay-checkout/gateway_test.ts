import { checkoutHandler } from "./index.ts";
import { webhookHandler } from "../razorpay-webhook/index.ts";
import type { Transport } from "./gateway.ts";

const storeOrder = "91000000-0000-0000-0000-000000000001";
const customer = "91000000-0000-0000-0000-000000000002";
const storePayment = "91000000-0000-0000-0000-000000000003";
const token = "a".repeat(64);
const receipt = "b" + storeOrder.replaceAll("-", "");
const refundReceipt = "r" + storePayment.replaceAll("-", "");
const accessToken = "bakery-qa-customer-token-not-a-live-credential";
const environment: Record<string, string> = {
  SUPABASE_URL: "https://backend.example",
  SUPABASE_ANON_KEY: "fake-public-value",
  SUPABASE_SERVICE_ROLE_KEY: "fake-service-token",
  RAZORPAY_MODE: "test",
  RAZORPAY_KEY_ID: "rzp_test_mockQA",
  RAZORPAY_KEY_SECRET: "mock-private-gateway-test",
  RAZORPAY_WEBHOOK_SECRET: "mock-private-hook-test",
  RAZORPAY_CHECKOUT_URL: "https://bakery.example/app/razorpay-checkout.html",
  RAZORPAY_STOREFRONT_URL: "https://bakery.example/app/",
  RAZORPAY_CALLBACK_URL:
    "https://backend.example/functions/v1/razorpay-checkout",
  RAZORPAY_RECONCILE_SECRET: "mock-private-scheduler-secret-for-tests",
};

function assert(
  condition: unknown,
  message = "Assertion failed",
): asserts condition {
  if (!condition) throw new Error(message);
}

const json = (data: unknown, status = 200) =>
  new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json" },
  });

function body(init?: RequestInit): Record<string, unknown> {
  return JSON.parse(String(init?.body));
}

function route(
  handler: (
    url: URL,
    init?: RequestInit,
  ) => Response | Promise<Response>,
): Transport {
  return (input, options) =>
    Promise.resolve(handler(new URL(String(input)), options));
}

function req(
  action: string,
  more: Record<string, unknown> = {},
  authed = true,
) {
  return new Request(environment.RAZORPAY_CALLBACK_URL, {
    method: "POST",
    headers: authed ? { authorization: `Bearer ${accessToken}` } : {},
    body: JSON.stringify({ action, ...more }),
  });
}

async function sign(message: string, secret: string) {
  const utf8 = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    utf8.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const bytes = new Uint8Array(
    await crypto.subtle.sign("HMAC", key, utf8.encode(message)),
  );
  return Array.from(bytes, (value) => value.toString(16).padStart(2, "0")).join(
    "",
  );
}

Deno.test("authenticated preparation uses server paise and returns only a scoped launch ticket", async () => {
  let called = 0;
  const transport = route((url, init) => {
    called++;
    const auth = new Headers(init?.headers).get("authorization");
    switch (url.pathname) {
      case "/auth/v1/user":
        assert(auth === `Bearer ${accessToken}`);
        return json({ id: customer, email: "private@example.invalid" });
      case "/rest/v1/rpc/reserve_razorpay_order":
        assert(auth === `Bearer ${accessToken}`);
        assert(
          (body(init).p_request as Record<string, unknown>).loyalty_points ===
            5,
        );
        return json({ order_id: storeOrder });
      case "/rest/v1/rpc/claim_razorpay_order":
        assert(auth === "Bearer fake-service-token");
        assert(body(init).p_customer === customer);
        return json({
          state: "pending",
          order_id: storeOrder,
          amount: 4500,
          create_allowed: true,
          receipt,
        });
      case "/v1/orders":
        assert(url.host === "api.razorpay.com");
        assert(init?.method === "POST");
        assert(body(init).amount === 4500);
        assert(body(init).partial_payment === false);
        return json({
          id: "order_TestOrder",
          receipt,
          amount: 4500,
          currency: "INR",
        });
      case "/rest/v1/rpc/bind_razorpay_order":
        assert(
          body(init).p_receipt === receipt && body(init).p_amount === 4500,
        );
        return new Response(null, { status: 204 });
      case "/rest/v1/rpc/create_razorpay_checkout_ticket":
        return json(token);
      default:
        throw new Error(`Unexpected path ${url.pathname}`);
    }
  });
  const response = await checkoutHandler(
    (name) => environment[name],
    transport,
  )(
    req("prepare", {
      checkout: { amount: 1, payment: "upi", loyalty_points: 5 },
    }),
  );
  assert(response.status === 200 && called === 6);
  const result = await response.json();
  assert(
    result.checkout_url === `${environment.RAZORPAY_CHECKOUT_URL}#${token}`,
  );
  assert(!JSON.stringify(result).includes(accessToken));
  assert(!JSON.stringify(result).includes("private@example.invalid"));
  assert(!JSON.stringify(result).includes("mock-private"));
});

Deno.test("unauthenticated submissions and a live key configured in test mode stop before gateway use", async () => {
  let calls = 0;
  const send = route(() => {
    calls++;
    throw new Error("No external API is expected");
  });
  const auth = await checkoutHandler((name) => environment[name], send)(
    req("prepare", { checkout: {} }, false),
  );
  assert(auth.status === 401);
  const mode = await checkoutHandler(
    (name) =>
      name === "RAZORPAY_KEY_ID" ? "rzp_live_mockMismatch" : environment[name],
    send,
  )(req("prepare"));
  assert(mode.status === 503 && calls === 0);
});

Deno.test("ambiguous gateway retry checks the stored receipt without creating again", async () => {
  let writes = 0;
  const transport = route((url, init) => {
    switch (url.pathname) {
      case "/auth/v1/user":
        return json({ id: customer });
      case "/rest/v1/rpc/claim_razorpay_order":
        return json({
          state: "pending",
          order_id: storeOrder,
          amount: 4500,
          create_allowed: false,
          receipt,
        });
      case "/v1/orders":
        assert(url.searchParams.get("receipt") === receipt);
        if (init?.method === "POST") writes++;
        return json({ items: [] });
      default:
        throw new Error(`Unexpected path ${url.pathname}`);
    }
  });
  const response = await checkoutHandler(
    (name) => environment[name],
    transport,
  )(
    req("resume", { order_id: storeOrder }),
  );
  assert(response.status === 202 && writes === 0);
  assert((await response.json()).state === "pending");
});

Deno.test("callback requires valid HMAC and fresh gateway capture, then redirects to configured shop", async () => {
  let read = 0;
  let written = 0;
  const transport = route((url, init) => {
    switch (url.pathname) {
      case "/v1/payments/pay_TestPayment":
        read++;
        return json({
          id: "pay_TestPayment",
          order_id: "order_TestOrder",
          amount: 4500,
          status: "captured",
          currency: "INR",
        });
      case "/rest/v1/rpc/confirm_razorpay_capture":
        written++;
        assert(body(init).p_amount === 4500);
        return new Response(null, { status: 204 });
      default:
        throw new Error(`Unexpected path ${url.pathname}`);
    }
  });
  const handle = checkoutHandler((name) => environment[name], transport);
  const form = new URLSearchParams({
    razorpay_order_id: "order_TestOrder",
    razorpay_payment_id: "pay_TestPayment",
    razorpay_signature: "1".repeat(64),
    redirect: "https://unrelated.example",
  });
  const send = () =>
    handle(
      new Request(`${environment.RAZORPAY_CALLBACK_URL}?action=callback`, {
        method: "POST",
        body: form,
      }),
    );
  assert((await send()).status === 401);
  assert(Number(read) === 0 && Number(written) === 0);
  form.set(
    "razorpay_signature",
    await sign(
      "order_TestOrder|pay_TestPayment",
      environment.RAZORPAY_KEY_SECRET,
    ),
  );
  const response = await send();
  assert(response.status === 303);
  assert(
    response.headers.get("location") === "https://bakery.example/app/#/orders",
  );
  assert(Number(read) === 1 && Number(written) === 1);
});

Deno.test("signed capture and refund webhook events use only verified payloads", async () => {
  const paths: string[] = [];
  const transport = route((url, init) => {
    paths.push(url.pathname);
    assert(
      new Headers(init?.headers).get("authorization") ===
        "Bearer fake-service-token",
    );
    assert(body(init).p_amount === 4500);
    return new Response(null, { status: 204 });
  });
  const handler = webhookHandler((name) => environment[name], transport);
  const capture = JSON.stringify({
    event: "payment.captured",
    payload: {
      payment: {
        entity: {
          id: "pay_TestPayment",
          order_id: "order_TestOrder",
          amount: 4500,
          status: "captured",
          currency: "INR",
        },
      },
    },
  });
  const send = async (message: string, signed: string = message) =>
    handler(
      new Request("https://backend.example/functions/v1/razorpay-webhook", {
        method: "POST",
        headers: {
          "x-razorpay-event-id": "gateway-test-provider-event",
          "x-razorpay-signature": await sign(
            signed,
            environment.RAZORPAY_WEBHOOK_SECRET,
          ),
        },
        body: message,
      }),
    );
  assert((await send(capture.replace("4500", "1"), capture)).status === 401);
  assert((await send(capture)).status === 204);
  const refund = JSON.stringify({
    event: "refund.processed",
    payload: {
      refund: {
        entity: {
          id: "rfnd_TestRefund",
          payment_id: "pay_TestPayment",
          receipt: refundReceipt,
          amount: 4500,
          status: "processed",
        },
      },
    },
  });
  assert((await send(refund)).status === 204);
  assert(
    paths.join(",") ===
      "/rest/v1/rpc/confirm_razorpay_capture,/rest/v1/rpc/record_razorpay_refund",
  );
});

Deno.test("refund calls provider only after staff RPC grants access, at the recorded payment amount", async () => {
  let allow = false;
  let sends = 0;
  const transport = route((url, init) => {
    switch (url.pathname) {
      case "/auth/v1/user":
        return json({ id: customer });
      case "/rest/v1/rpc/request_razorpay_refund":
        return allow
          ? json(storePayment)
          : json({ code: "42501", message: "Staff only" }, 403);
      case "/rest/v1/rpc/claim_razorpay_refund":
        return json({
          state: "queued",
          amount: 4500,
          create_allowed: true,
          receipt: refundReceipt,
          provider_payment_id: "pay_TestPayment",
        });
      case "/v1/payments/pay_TestPayment/refund":
        sends++;
        assert(
          body(init).amount === 4500 && body(init).receipt === refundReceipt,
        );
        return json({
          id: "rfnd_TestRefund",
          payment_id: "pay_TestPayment",
          amount: 4500,
          receipt: refundReceipt,
          status: "pending",
        });
      case "/rest/v1/rpc/record_razorpay_refund":
        assert(body(init).p_status === "pending");
        return new Response(null, { status: 204 });
      default:
        throw new Error(`Unexpected path ${url.pathname}`);
    }
  });
  const handle = checkoutHandler((name) => environment[name], transport);
  assert(
    (await handle(req("refund", { order_id: storeOrder }))).status === 403,
  );
  assert(Number(sends) === 0);
  allow = true;
  const response = await handle(
    req("refund", { order_id: storeOrder, amount: 1 }),
  );
  assert(response.status === 200 && Number(sends) === 1);
  assert((await response.json()).state === "submitted");
});

Deno.test("scheduler authenticates, expires old holds and reports inconclusive provider calls", async () => {
  const paths: string[] = [];
  const transport = route((url) => {
    paths.push(url.pathname);
    switch (url.pathname) {
      case "/rest/v1/rpc/list_razorpay_reconciliation":
        return json({
          refunds: [],
          orders: [{
            order_id: storeOrder,
            expires_at: "2020-01-01T00:00:00.000Z",
            receipt,
            provider_order_id: "order_TestOrder",
            amount: 4500,
          }],
        });
      case "/rest/v1/rpc/expire_razorpay_order":
        return json(true);
      case "/v1/orders/order_TestOrder/payments":
        return new Response(null, { status: 503 });
      default:
        throw new Error(`Unexpected path ${url.pathname}`);
    }
  });
  const handle = checkoutHandler((name) => environment[name], transport);
  assert((await handle(req("reconcile"))).status === 401);
  assert(paths.length === 0);
  const response = await handle(
    new Request(environment.RAZORPAY_CALLBACK_URL, {
      method: "POST",
      body: '{"action":"reconcile"}',
      headers: {
        "x-bakery-reconcile-secret": environment.RAZORPAY_RECONCILE_SECRET,
      },
    }),
  );
  assert(response.status === 503);
  assert(paths[1] === "/rest/v1/rpc/expire_razorpay_order");
  assert((await response.json()).errors === 1);
});

Deno.test("scheduler still releases expired inventory when Razorpay cannot be configured", async () => {
  const transport = route((url) => {
    switch (url.pathname) {
      case "/rest/v1/rpc/list_razorpay_reconciliation":
        return json({
          refunds: [storePayment],
          orders: [{
            order_id: storeOrder,
            expires_at: "2020-01-01T00:00:00.000Z",
            receipt,
            provider_order_id: "order_TestOrder",
            amount: 4500,
          }],
        });
      case "/rest/v1/rpc/expire_razorpay_order":
        return json(true);
      default:
        throw new Error(`Unexpected path ${url.pathname}`);
    }
  });
  let released = 0;
  const handle = checkoutHandler(
    (name) => name === "RAZORPAY_KEY_SECRET" ? undefined : environment[name],
    (input, init) => {
      if (String(input).endsWith("/expire_razorpay_order")) released++;
      return transport(input, init);
    },
  );
  assert((await handle(req("reconcile"))).status === 401);
  assert(released === 0);
  const response = await handle(
    new Request(environment.RAZORPAY_CALLBACK_URL, {
      method: "POST",
      body: '{"action":"reconcile"}',
      headers: {
        "x-bakery-reconcile-secret": environment.RAZORPAY_RECONCILE_SECRET,
      },
    }),
  );
  assert(response.status === 503);
  assert(Number(released) === 1);
  const report = await response.json();
  assert(report.gateway_configured === false && report.errors === 0);
});
