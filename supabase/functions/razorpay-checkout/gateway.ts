export type Transport = typeof fetch;
export type Env = (name: string) => string | undefined;
export type Data = Record<string, unknown>;

const utf8 = new TextEncoder();

export class RequestError extends Error {
  constructor(
    readonly status: number,
    message: string,
    readonly code?: string,
  ) {
    super(message);
  }
}

export function record(value: unknown): Data {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new RequestError(400, "Invalid request data");
  }
  return value as Data;
}

export function matches(value: unknown, pattern: RegExp): value is string {
  return typeof value === "string" && pattern.test(value);
}

export const localId = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
export const orderId = /^order_[A-Za-z0-9]{1,80}$/;
export const paymentId = /^pay_[A-Za-z0-9]{1,80}$/;
export const refundId = /^rfnd_[A-Za-z0-9]{1,80}$/;
export const receiptId = /^[br][a-f0-9]{32}$/;

export function amount(value: unknown): value is number {
  return typeof value === "number" && Number.isSafeInteger(value) && value > 0;
}

export async function readBody(
  request: Request,
  limit = 32_768,
): Promise<Uint8Array<ArrayBuffer>> {
  const reader = request.body?.getReader();
  if (!reader) throw new RequestError(400, "A request body is required");
  const bytes = new Uint8Array(limit);
  let size = 0;
  try {
    while (true) {
      const result = await reader.read();
      if (result.done) break;
      if (size + result.value.length > limit) {
        await reader.cancel();
        throw new RequestError(413, "The request body is too large");
      }
      bytes.set(result.value, size);
      size += result.value.length;
    }
  } finally {
    reader.releaseLock();
  }
  return bytes.slice(0, size);
}

export function decode(body: Uint8Array): string {
  return new TextDecoder("utf-8", { fatal: true }).decode(body);
}

export async function verifySignature(
  body: Uint8Array<ArrayBuffer>,
  secret: string,
  hex: string,
): Promise<boolean> {
  if (!/^[0-9a-f]{64}$/i.test(hex)) return false;
  const signature = Uint8Array.from(
    hex.match(/../g)!.map((pair) => Number.parseInt(pair, 16)),
  );
  const key = await crypto.subtle.importKey(
    "raw",
    utf8.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["verify"],
  );
  return crypto.subtle.verify("HMAC", key, signature, body);
}

export async function matchSecret(
  value: string,
  secret: string,
): Promise<boolean> {
  const key = await crypto.subtle.importKey(
    "raw",
    utf8.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign", "verify"],
  );
  const reference = await crypto.subtle.sign("HMAC", key, utf8.encode(secret));
  return crypto.subtle.verify("HMAC", key, reference, utf8.encode(value));
}

export class SupabaseApi {
  readonly #url: URL;
  readonly #privateKey: string;

  constructor(env: Env, readonly send: Transport) {
    const url = env("SUPABASE_URL");
    const privateKey = env("SUPABASE_SERVICE_ROLE_KEY");
    if (!url || !privateKey) {
      throw new RequestError(503, "Payments are unavailable");
    }
    this.#url = new URL(url);
    this.#privateKey = privateKey;
  }

  async requireUser(request: Request, env: Env): Promise<string> {
    const token = request.headers.get("authorization");
    const key = env("SUPABASE_ANON_KEY") ?? env("SUPABASE_PUBLISHABLE_KEY");
    if (!key || !token || !/^Bearer \S{30,4096}$/.test(token)) {
      throw new RequestError(401, "Sign in to continue");
    }
    const response = await this.send(new URL("/auth/v1/user", this.#url), {
      headers: { apikey: key, authorization: token },
      signal: AbortSignal.timeout(7000),
    });
    if (!response.ok) {
      throw new RequestError(401, "Sign in to continue");
    }
    const data = record(await response.json());
    if (!matches(data.id, localId)) {
      throw new RequestError(401, "Sign in to continue");
    }
    return data.id;
  }

  async rpc(
    operation: string,
    body: Data,
    user?: { request: Request; env: Env },
  ): Promise<unknown> {
    const key = user
      ? (user.env("SUPABASE_ANON_KEY") ?? user.env("SUPABASE_PUBLISHABLE_KEY"))
      : this.#privateKey;
    const auth = user
      ? user.request.headers.get("authorization")
      : `Bearer ${this.#privateKey}`;
    if (!key || !auth) {
      throw new RequestError(401, "Sign in to continue");
    }
    const response = await this.send(
      new URL(`/rest/v1/rpc/${operation}`, this.#url),
      {
        method: "POST",
        headers: {
          apikey: key,
          authorization: auth,
          "content-type": "application/json",
        },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(7000),
      },
    );
    if (response.ok) {
      return response.status === 204 ? null : await response.json();
    }
    const data = record(await response.json().catch(() => ({})));
    if (
      user && typeof data.message === "string" &&
      ["22023", "42501", "P0001", "55000", "P0002"].includes(String(data.code))
    ) {
      throw new RequestError(
        data.code === "42501" ? 403 : 409,
        data.message,
      );
    }
    throw new RequestError(503, "The payment update could not be completed");
  }
}

export interface GatewayOrder {
  id: string;
  receipt: string;
  amount: number;
  currency: "INR";
}

export interface Capture {
  id: string;
  order_id: string;
  status: "captured";
  amount: number;
  currency: "INR";
}

export interface Refund {
  id: string;
  payment_id: string;
  receipt?: string;
  status: "pending" | "processed" | "failed";
  amount: number;
}

export function readCapture(value: unknown): Capture | undefined {
  const payment = record(value);
  if (
    payment.status !== "captured" || payment.currency !== "INR" ||
    !matches(payment.order_id, orderId) || !matches(payment.id, paymentId) ||
    !amount(payment.amount)
  ) return undefined;
  return payment as unknown as Capture;
}

export function readRefund(value: unknown): Refund {
  const refund = record(value);
  if (
    !matches(refund.id, refundId) || !matches(refund.payment_id, paymentId) ||
    !amount(refund.amount) ||
    !["pending", "processed", "failed"].includes(String(refund.status)) ||
    (refund.receipt != null && !matches(refund.receipt, receiptId))
  ) throw new RequestError(503, "The gateway refund could not be verified");
  return refund as unknown as Refund;
}

export class RazorpayApi {
  readonly #authorization: string;
  readonly keyId: string;
  readonly secret: string;

  constructor(env: Env, readonly send: Transport) {
    const mode = env("RAZORPAY_MODE");
    const keyId = env("RAZORPAY_KEY_ID");
    const secret = env("RAZORPAY_KEY_SECRET");
    if (
      (mode !== "test" && mode !== "live") || !secret ||
      !matches(keyId, new RegExp(`^rzp_${mode}_[A-Za-z0-9]{1,80}$`))
    ) throw new RequestError(503, "Payments are unavailable");
    this.keyId = keyId;
    this.secret = secret;
    this.#authorization = `Basic ${btoa(`${keyId}:${secret}`)}`;
  }

  async #call(path: string, body?: Data): Promise<Data> {
    const response = await this.send(
      new URL(path, "https://api.razorpay.com"),
      {
        method: body ? "POST" : "GET",
        headers: {
          authorization: this.#authorization,
          "content-type": "application/json",
        },
        body: body ? JSON.stringify(body) : undefined,
        signal: AbortSignal.timeout(7000),
      },
    );
    if (!response.ok) {
      throw new RequestError(
        503,
        "The payment provider could not finish the request",
      );
    }
    return record(await response.json());
  }

  async order(reservation: Data): Promise<GatewayOrder | undefined> {
    const { receipt } = reservation;
    if (!matches(receipt, receiptId) || !amount(reservation.amount)) {
      throw new RequestError(503, "The reservation could not be verified");
    }
    const find = async () => {
      const response = await this.#call(
        `/v1/orders?receipt=${encodeURIComponent(receipt)}&count=100`,
      );
      const candidates = Array.isArray(response.items)
        ? response.items.map(record).filter((order) =>
          order.receipt === receipt
        )
        : [];
      if (candidates.length > 1) {
        throw new RequestError(503, "The gateway order needs reconciliation");
      }
      return candidates[0];
    };
    const order = reservation.create_allowed === true
      ? await this.#call("/v1/orders", {
        receipt,
        amount: reservation.amount,
        currency: "INR",
        partial_payment: false,
      })
      : await find();
    if (!order) return undefined;
    if (
      !matches(order.id, orderId) || order.receipt !== receipt ||
      order.amount !== reservation.amount || order.currency !== "INR"
    ) throw new RequestError(503, "The gateway order could not be verified");
    return order as unknown as GatewayOrder;
  }

  async capturedPayment(
    order: string,
    payment: string,
  ): Promise<Capture | undefined> {
    if (!matches(order, orderId) || !matches(payment, paymentId)) {
      throw new RequestError(400, "Invalid gateway references");
    }
    const data = await this.#call(`/v1/payments/${payment}`);
    if (data.id !== payment || data.order_id !== order) {
      throw new RequestError(503, "The gateway payment could not be verified");
    }
    return readCapture(data);
  }

  async capturedForOrder(order: string): Promise<Capture | undefined> {
    if (!matches(order, orderId)) {
      throw new RequestError(400, "Invalid gateway order");
    }
    const response = await this.#call(`/v1/orders/${order}/payments`);
    if (!Array.isArray(response.items)) return undefined;
    const matching = response.items.map(readCapture)
      .filter((value) => value?.order_id === order);
    if (matching.length > 1) {
      throw new RequestError(
        503,
        "Multiple captured payments need reconciliation",
      );
    }
    return matching[0];
  }

  async refund(job: Data): Promise<Refund | undefined> {
    const { receipt, provider_payment_id: payment, provider_refund_id: id } =
      job;
    if (
      !matches(receipt, receiptId) || !matches(payment, paymentId) ||
      !amount(job.amount)
    ) throw new RequestError(503, "The refund request could not be verified");
    const base = `/v1/payments/${payment}/refunds`;
    let candidate: Data | undefined;
    if (matches(id, refundId)) {
      candidate = await this.#call(`${base}/${id}`);
    } else if (job.create_allowed === true) {
      candidate = await this.#call(`/v1/payments/${payment}/refund`, {
        amount: job.amount,
        receipt,
        speed: "normal",
      });
    } else {
      const response = await this.#call(`${base}?count=100`);
      const matching = Array.isArray(response.items)
        ? response.items.map(record).filter((refund) =>
          refund.receipt === receipt
        )
        : [];
      if (matching.length > 1) {
        throw new RequestError(503, "The gateway refund needs reconciliation");
      }
      candidate = matching[0];
      if (candidate === undefined) return undefined;
    }
    const verified = readRefund(candidate);
    if (
      verified.payment_id !== payment || verified.amount !== job.amount ||
      (id ? verified.id !== id : verified.receipt !== receipt)
    ) throw new RequestError(503, "The gateway refund could not be verified");
    return verified;
  }
}

export async function recordCapture(
  api: SupabaseApi,
  eventId: string,
  payment: Capture,
): Promise<void> {
  await api.rpc("confirm_razorpay_capture", {
    p_event_id: eventId,
    p_provider_order_id: payment.order_id,
    p_provider_payment_id: payment.id,
    p_amount: payment.amount,
    p_currency: payment.currency,
  });
}

export async function recordRefund(
  api: SupabaseApi,
  refund: Refund,
): Promise<void> {
  await api.rpc("record_razorpay_refund", {
    p_provider_payment_id: refund.payment_id,
    p_provider_refund_id: refund.id,
    p_receipt: refund.receipt ?? null,
    p_amount: refund.amount,
    p_status: refund.status,
  });
}
