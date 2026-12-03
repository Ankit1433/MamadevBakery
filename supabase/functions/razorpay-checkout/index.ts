import {
  type Data,
  decode,
  type Env,
  localId,
  matches,
  matchSecret,
  orderId,
  paymentId,
  RazorpayApi,
  readBody,
  receiptId,
  record,
  recordCapture,
  recordRefund,
  RequestError,
  SupabaseApi,
  type Transport,
  verifySignature,
} from "./gateway.ts";

const cors = {
  "access-control-allow-origin": "*",
  "access-control-allow-headers":
    "authorization, apikey, content-type, x-client-info",
  "access-control-allow-methods": "POST, OPTIONS",
  "cache-control": "no-store",
};

function json(data: Data, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...cors, "content-type": "application/json" },
  });
}

function configuredUrl(env: Env, name: string): URL {
  const value = env(name);
  if (!value) throw new RequestError(503, "Payments are unavailable");
  const url = new URL(value);
  const local = env("RAZORPAY_MODE") === "test" &&
    ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname) &&
    url.protocol === "http:";
  if (
    (!local && url.protocol !== "https:") || url.username || url.password ||
    url.hash || url.search
  ) throw new RequestError(503, "Payments are unavailable");
  return url;
}

function launchConfig(env: Env) {
  const checkout = configuredUrl(env, "RAZORPAY_CHECKOUT_URL");
  const storefront = configuredUrl(env, "RAZORPAY_STOREFRONT_URL");
  const callback = configuredUrl(env, "RAZORPAY_CALLBACK_URL");
  if (
    checkout.origin !== storefront.origin ||
    !checkout.pathname.endsWith("/razorpay-checkout.html") ||
    !callback.pathname.endsWith("/razorpay-checkout")
  ) throw new RequestError(503, "Payments are unavailable");
  callback.searchParams.set("action", "callback");
  storefront.hash = "/orders";
  return { checkout, storefront, callback };
}

async function loadRequest(request: Request): Promise<Data> {
  const body = await readBody(request, 36_000);
  try {
    return record(JSON.parse(decode(body)));
  } catch {
    throw new RequestError(400, "Invalid payment request");
  }
}

async function bindIfNeeded(
  api: SupabaseApi,
  gateway: RazorpayApi,
  reservation: Data,
): Promise<string | undefined> {
  if (matches(reservation.provider_order_id, orderId)) {
    return reservation.provider_order_id;
  }
  const order = await gateway.order(reservation);
  if (!order) return undefined;
  await api.rpc("bind_razorpay_order", {
    p_order_id: reservation.order_id,
    p_provider_order_id: order.id,
    p_receipt: order.receipt,
    p_amount: order.amount,
    p_currency: order.currency,
  });
  return order.id;
}

async function processRefund(
  api: SupabaseApi,
  gateway: RazorpayApi,
  payment: string,
): Promise<string> {
  const job = record(
    await api.rpc("claim_razorpay_refund", { p_payment_id: payment }),
  );
  if (job.state === "processed" || job.state === "failed") return job.state;
  const refund = await gateway.refund(job);
  if (!refund) return "queued";
  await recordRefund(api, refund);
  return refund.status === "pending" ? "submitted" : refund.status;
}

async function reconcile(
  api: SupabaseApi,
  env: Env,
  transport: Transport,
): Promise<Response> {
  let gateway: RazorpayApi | undefined;
  try {
    gateway = new RazorpayApi(env, transport);
  } catch (error) {
    if (!(error instanceof RequestError)) throw error;
  }
  const pending = record(await api.rpc("list_razorpay_reconciliation", {}));
  const work: (() => Promise<void>)[] = [];
  for (const value of Array.isArray(pending.orders) ? pending.orders : []) {
    const reservation = record(value);
    if (
      !matches(reservation.order_id, localId) ||
      !matches(reservation.receipt, receiptId)
    ) continue;
    work.push(async () => {
      // Release local stock even when a remote network call is inconclusive.
      if (Date.parse(String(reservation.expires_at)) <= Date.now()) {
        await api.rpc("expire_razorpay_order", {
          p_order_id: reservation.order_id,
        });
      }
      if (
        !reservation.creation_attempted_at && !reservation.provider_order_id
      ) return;
      if (!gateway) return;
      const id = await bindIfNeeded(api, gateway, reservation);
      if (!id) return;
      const capture = await gateway.capturedForOrder(id);
      if (capture) await recordCapture(api, `reconcile-${capture.id}`, capture);
    });
  }
  for (const payment of Array.isArray(pending.refunds) ? pending.refunds : []) {
    if (matches(payment, localId)) {
      work.push(async () => {
        if (gateway) await processRefund(api, gateway, payment);
      });
    }
  }
  let index = 0;
  let errors = 0;
  await Promise.all(
    Array.from({ length: Math.min(work.length, 8) }, async () => {
      while (index < work.length) {
        const run = work[index++];
        try {
          await run();
        } catch {
          errors++;
        }
      }
    }),
  );
  return json(
    { checked: work.length, errors, gateway_configured: gateway !== undefined },
    errors || !gateway ? 503 : 200,
  );
}

export function checkoutHandler(env: Env, transport: Transport = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: cors });
    }
    if (request.method !== "POST") {
      return json({ message: "Method not allowed" }, 405);
    }
    try {
      const api = new SupabaseApi(env, transport);
      if (new URL(request.url).searchParams.get("action") === "callback") {
        const gateway = new RazorpayApi(env, transport);
        const config = launchConfig(env);
        const form = new URLSearchParams(decode(await readBody(request, 8192)));
        const order = form.get("razorpay_order_id");
        const payment = form.get("razorpay_payment_id");
        if (
          !matches(order, orderId) || !matches(payment, paymentId) ||
          !await verifySignature(
            new TextEncoder().encode(`${order}|${payment}`),
            gateway.secret,
            form.get("razorpay_signature") ?? "",
          )
        ) {
          return json({ message: "Invalid payment signature" }, 401);
        }
        const capture = await gateway.capturedPayment(order, payment);
        if (capture) {
          await recordCapture(api, `callback-${capture.id}`, capture);
        }
        return new Response(null, {
          status: 303,
          headers: {
            location: config.storefront.href,
            "cache-control": "no-store",
          },
        });
      }

      const body = await loadRequest(request);
      if (body.action === "reconcile") {
        const secret = env("RAZORPAY_RECONCILE_SECRET");
        if (
          !secret || secret.length < 32 ||
          !await matchSecret(
            request.headers.get("x-bakery-reconcile-secret") ?? "",
            secret,
          )
        ) {
          throw new RequestError(401, "Scheduler authorization is required");
        }
        return await reconcile(api, env, transport);
      }

      const gateway = new RazorpayApi(env, transport);
      if (body.action === "intent") {
        const config = launchConfig(env);
        if (!matches(body.ticket, /^[a-f0-9]{64}$/)) {
          throw new RequestError(400, "Invalid checkout session");
        }
        const details = await api.rpc("resolve_razorpay_checkout_ticket", {
          p_ticket: body.ticket,
        });
        if (!details) {
          throw new RequestError(409, "This checkout session has expired");
        }
        return json({
          ...record(details),
          key_id: gateway.keyId,
          callback_url: config.callback.href,
          storefront_url: config.storefront.href,
          mode: env("RAZORPAY_MODE"),
        });
      }

      const user = await api.requireUser(request, env);
      const caller = { request, env };
      if (body.action === "refund") {
        if (!matches(body.order_id, localId)) {
          throw new RequestError(400, "Invalid order reference");
        }
        const payment = await api.rpc("request_razorpay_refund", {
          p_order_id: body.order_id,
        }, caller);
        if (!matches(payment, localId)) {
          throw new RequestError(503, "The refund could not be verified");
        }
        return json({ state: await processRefund(api, gateway, payment) });
      }
      const config = launchConfig(env);
      let id = body.order_id;
      if (body.action === "prepare") {
        const reservation = record(
          await api.rpc(
            "reserve_razorpay_order",
            { p_request: record(body.checkout) },
            caller,
          ),
        );
        id = reservation.order_id;
      } else if (body.action !== "resume") {
        throw new RequestError(400, "Invalid payment action");
      }
      if (!matches(id, localId)) {
        throw new RequestError(400, "Invalid order reference");
      }
      const reserved = record(
        await api.rpc("claim_razorpay_order", {
          p_order_id: id,
          p_customer: user,
        }),
      );
      if (reserved.state === "paid") {
        return json({ order_id: id, state: "paid" });
      }
      if (reserved.state !== "pending") {
        // A closed hold can be released immediately without the background worker.
        await api.rpc("expire_razorpay_order", { p_order_id: id });
        throw new RequestError(
          409,
          "This payment reservation has closed",
          "closed",
        );
      }
      try {
        if (!await bindIfNeeded(api, gateway, reserved)) {
          return json({ order_id: id, state: "pending" }, 202);
        }
        const ticket = await api.rpc("create_razorpay_checkout_ticket", {
          p_order_id: id,
        });
        if (!matches(ticket, /^[a-f0-9]{64}$/)) {
          throw new RequestError(
            503,
            "The checkout session could not be created",
          );
        }
        config.checkout.hash = ticket;
        return json({
          order_id: id,
          state: "ready",
          checkout_url: config.checkout.href,
        });
      } catch {
        // The local order is durable. Give the client its tracking ID even when
        // provider creation or the bind response was ambiguous.
        return json({ order_id: id, state: "pending" }, 202);
      }
    } catch (error) {
      return error instanceof RequestError
        ? json({ message: error.message, code: error.code }, error.status)
        : json(
          { message: "The payment service could not finish the request" },
          503,
        );
    }
  };
}

if (import.meta.main) Deno.serve(checkoutHandler((name) => Deno.env.get(name)));
