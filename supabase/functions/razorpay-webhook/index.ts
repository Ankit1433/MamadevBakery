import {
  decode,
  type Env,
  matches,
  readBody,
  readCapture,
  readRefund,
  record,
  recordCapture,
  recordRefund,
  RequestError,
  SupabaseApi,
  type Transport,
  verifySignature,
} from "../razorpay-checkout/gateway.ts";

export function webhookHandler(env: Env, transport: Transport = fetch) {
  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") {
      return new Response("Method not allowed", { status: 405 });
    }
    const secret = env("RAZORPAY_WEBHOOK_SECRET");
    if (!secret) return new Response("Webhook is unavailable", { status: 503 });
    const signature = request.headers.get("x-razorpay-signature") ?? "";
    const eventId = request.headers.get("x-razorpay-event-id");
    if (!matches(eventId, /^[A-Za-z0-9_-]{1,120}$/)) {
      return new Response("Invalid webhook headers", { status: 400 });
    }
    let body: Uint8Array<ArrayBuffer>;
    try {
      body = await readBody(request, 65_536);
    } catch (error) {
      return new Response("Invalid webhook body", {
        status: error instanceof RequestError ? error.status : 400,
      });
    }
    if (!await verifySignature(body, secret, signature)) {
      return new Response("Invalid webhook signature", { status: 401 });
    }

    let event;
    try {
      event = record(JSON.parse(decode(body)));
    } catch {
      return new Response("Invalid webhook event", { status: 400 });
    }
    if (
      typeof event.event !== "string" ||
      !["payment.captured", "refund.processed", "refund.failed"].includes(
        event.event,
      )
    ) return new Response(null, { status: 204 });

    let apply: (api: SupabaseApi) => Promise<void>;
    try {
      const payload = record(event.payload);
      if (event.event === "payment.captured") {
        const payment = readCapture(record(payload.payment).entity);
        if (!payment) throw new Error("Invalid capture");
        apply = (api) => recordCapture(api, eventId, payment);
      } else {
        const refund = readRefund(record(payload.refund).entity);
        if (event.event !== `refund.${refund.status}`) {
          throw new Error("Invalid refund status");
        }
        apply = (api) => recordRefund(api, refund);
      }
    } catch {
      return new Response("Invalid webhook event", { status: 400 });
    }
    try {
      await apply(new SupabaseApi(env, transport));
      return new Response(null, { status: 204 });
    } catch {
      console.error("Verified gateway webhook could not be recorded");
      return new Response("Payment update could not be recorded", {
        status: 503,
      });
    }
  };
}

if (import.meta.main) Deno.serve(webhookHandler((name) => Deno.env.get(name)));
