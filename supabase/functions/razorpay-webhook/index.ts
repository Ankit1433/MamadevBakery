const maxBodyBytes = 256 * 1024;
const encoder = new TextEncoder();

async function readBody(
  request: Request,
): Promise<Uint8Array<ArrayBuffer> | null> {
  if (
    !request.body ||
    Number(request.headers.get("content-length")) > maxBodyBytes
  ) {
    return null;
  }

  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let length = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      length += value.byteLength;
      if (length > maxBodyBytes) {
        await reader.cancel();
        return null;
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const data = new Uint8Array(length);
  let offset = 0;
  for (const chunk of chunks) {
    data.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return data;
}

async function signatureMatches(
  body: Uint8Array<ArrayBuffer>,
  secret: string,
  signature: string,
): Promise<boolean> {
  const bytes = new Uint8Array(32);
  for (let index = 0; index < bytes.length; index++) {
    bytes[index] = Number.parseInt(
      signature.slice(index * 2, index * 2 + 2),
      16,
    );
  }
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["verify"],
  );
  return crypto.subtle.verify("HMAC", key, bytes, body);
}

interface GatewayEvent {
  event?: string;
  payload?: {
    payment?: {
      entity?: {
        id?: string;
        order_id?: string;
        amount?: number;
        currency?: string;
        status?: string;
      };
    };
  };
}

Deno.serve(async (request) => {
  if (request.method !== "POST") {
    return new Response(null, { status: 405, headers: { allow: "POST" } });
  }

  const secret = Deno.env.get("RAZORPAY_WEBHOOK_SECRET");
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!secret || !supabaseUrl || !serviceKey) {
    return new Response("Online payments unavailable", { status: 503 });
  }

  const signature = request.headers.get("x-razorpay-signature") ?? "";
  const eventId = request.headers.get("x-razorpay-event-id") ?? "";
  if (
    !/^[0-9a-f]{64}$/i.test(signature) ||
    !/^[A-Za-z0-9_-]{1,120}$/.test(eventId)
  ) {
    return new Response("Invalid webhook headers", { status: 400 });
  }

  let body: Uint8Array<ArrayBuffer> | null;
  try {
    body = await readBody(request);
  } catch {
    return new Response("Invalid webhook body", { status: 400 });
  }
  if (!body) return new Response("Invalid webhook body size", { status: 413 });
  if (!await signatureMatches(body, secret, signature)) {
    return new Response("Invalid webhook signature", { status: 401 });
  }

  let event: GatewayEvent | null;
  try {
    event = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(body));
  } catch {
    return new Response("Invalid webhook body", { status: 400 });
  }
  if (!event || typeof event.event !== "string") {
    return new Response("Invalid webhook event", { status: 400 });
  }
  if (event.event !== "payment.captured") {
    return new Response(null, { status: 204 });
  }

  const payment = event.payload?.payment?.entity;
  if (
    !payment || payment.status !== "captured" || payment.currency !== "INR" ||
    typeof payment.amount !== "number" ||
    !Number.isSafeInteger(payment.amount) ||
    payment.amount <= 0 || typeof payment.order_id !== "string" ||
    !/^order_[A-Za-z0-9]{1,80}$/.test(payment.order_id) ||
    typeof payment.id !== "string" ||
    !/^pay_[A-Za-z0-9]{1,80}$/.test(payment.id)
  ) {
    return new Response("Invalid capture details", { status: 400 });
  }

  try {
    const rpc = await fetch(
      new URL("/rest/v1/rpc/confirm_razorpay_capture", supabaseUrl),
      {
        method: "POST",
        headers: {
          apikey: serviceKey,
          authorization: `Bearer ${serviceKey}`,
          "content-type": "application/json",
        },
        body: JSON.stringify({
          p_event_id: eventId,
          p_provider_order_id: payment.order_id,
          p_provider_payment_id: payment.id,
          p_amount: payment.amount,
          p_currency: payment.currency,
        }),
        signal: AbortSignal.timeout(8000),
      },
    );
    if (rpc.ok) return new Response(null, { status: 204 });
    console.error("Capture write failed", rpc.status);
  } catch {
    console.error("Capture write unavailable");
  }
  return new Response("Capture could not be recorded", { status: 503 });
});
