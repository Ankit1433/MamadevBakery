type Language = "en" | "gu" | "hi";

type Account = {
  client_email: string;
  private_key: string;
  project_id: string;
};

type Delivery = {
  id: number;
  lease_id: string;
  token: string;
  language: Language;
  order_id: string | null;
  order_status: string | null;
  notification_id: string;
};

type Result = {
  outcome: "sent" | "retry" | "discard" | "invalid_token";
  detail: string;
};

const copy: Record<Language, { title: string; body: string }> = {
  en: {
    title: "Bakery order update",
    body: "Open the bakery app to see your order.",
  },
  gu: {
    title: "બેકરી ઓર્ડરની માહિતી",
    body: "ઓર્ડર જોવા બેકરી ઍપ ખોલો.",
  },
  hi: {
    title: "बेकरी ऑर्डर अपडेट",
    body: "ऑर्डर देखने के लिए बेकरी ऐप खोलें।",
  },
};

const statusBodies: Record<string, [string, string, string]> = {
  placed: [
    "Your order was placed.",
    "તમારો ઓર્ડર નોંધાયો છે.",
    "आपका ऑर्डर दर्ज हो गया है।",
  ],
  confirmed: [
    "The bakery confirmed your order.",
    "બેકરીએ તમારો ઓર્ડર સ્વીકાર્યો છે.",
    "बेकरी ने आपका ऑर्डर स्वीकार कर लिया है।",
  ],
  preparing: [
    "The bakery is preparing your order.",
    "બેકરી તમારો ઓર્ડર તૈયાર કરી રહી છે.",
    "बेकरी आपका ऑर्डर तैयार कर रही है।",
  ],
  ready_for_pickup: [
    "Your order is ready for pickup.",
    "તમારો ઓર્ડર લેવા તૈયાર છે.",
    "आपका ऑर्डर लेने के लिए तैयार है।",
  ],
  out_for_delivery: [
    "Your order is on the way.",
    "તમારો ઓર્ડર રસ્તામાં છે.",
    "आपका ऑर्डर रास्ते में है।",
  ],
  delivered: [
    "Your order is complete.",
    "તમારો ઓર્ડર પૂર્ણ થયો છે.",
    "आपका ऑर्डर पूरा हो गया है।",
  ],
};
const optionalCopy: Record<
  "birthday" | "promotion",
  Record<Language, { title: string; body: string }>
> = {
  birthday: {
    en: {
      title: "Birthday reminder",
      body: "The bakery can help with your celebration.",
    },
    gu: {
      title: "જન્મદિવસની યાદ અપાવે છે",
      body: "ઉજવણી માટે બેકરી તમારી મદદ કરી શકે છે.",
    },
    hi: {
      title: "जन्मदिन की याद",
      body: "बेकरी आपके जश्न की तैयारी में मदद कर सकती है।",
    },
  },
  promotion: {
    en: {
      title: "Bakery offer",
      body: "Open your profile in the bakery app for the offer code.",
    },
    gu: {
      title: "બેકરીની ઑફર",
      body: "ઑફર કોડ માટે બેકરી ઍપમાં તમારી પ્રોફાઇલ ખોલો.",
    },
    hi: {
      title: "बेकरी का ऑफ़र",
      body: "ऑफ़र कोड के लिए बेकरी ऐप में अपनी प्रोफ़ाइल खोलें।",
    },
  },
};

function notificationCopy(delivery: Delivery) {
  const status = delivery.order_status ?? "";
  if (status === "promotion" || status === "birthday") {
    return optionalCopy[status][delivery.language] ?? optionalCopy[status].en;
  }
  const localized = copy[delivery.language] ?? copy.en;
  const index = delivery.language === "gu"
    ? 1
    : delivery.language === "hi"
    ? 2
    : 0;
  return {
    ...localized,
    body: statusBodies[status]?.[index] ?? localized.body,
  };
}

const encoder = new TextEncoder();
const oauthUrl = "https://oauth2.googleapis.com/token";

function base64url(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-")
    .replaceAll("/", "_").replaceAll("=", "");
}

async function sameSecret(actual: string, required: string): Promise<boolean> {
  const digest = (value: string) =>
    crypto.subtle.digest("SHA-256", encoder.encode(value));
  const [a, b] = await Promise.all([digest(actual), digest(required)]);
  const left = new Uint8Array(a);
  const right = new Uint8Array(b);
  return left.reduce((different, byte, index) => {
    return different | (byte ^ right[index]);
  }, 0) === 0;
}

function readAccount(raw: string): Account {
  const account = JSON.parse(raw) as Partial<Account>;
  if (
    typeof account.client_email !== "string" ||
    typeof account.private_key !== "string" ||
    typeof account.project_id !== "string" ||
    !/^[a-z][a-z0-9-]{4,40}$/.test(account.project_id)
  ) {
    throw new Error("Invalid messaging service account configuration");
  }
  return account as Account;
}

async function accessToken(
  account: Account,
  transport: typeof fetch,
): Promise<string> {
  const pem = account.private_key
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "").replaceAll(/\s/g, "");
  const key = await crypto.subtle.importKey(
    "pkcs8",
    Uint8Array.from(atob(pem), (value) => value.charCodeAt(0)),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const encode = (data: object) =>
    base64url(encoder.encode(JSON.stringify(data)));
  const now = Math.floor(Date.now() / 1_000);
  const unsigned = `${encode({ alg: "RS256", typ: "JWT" })}.${
    encode({
      iss: account.client_email,
      scope: "https://www.googleapis.com/auth/firebase.messaging",
      aud: oauthUrl,
      iat: now,
      exp: now + 300,
    })
  }`;
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    encoder.encode(unsigned),
  );
  const response = await transport(oauthUrl, {
    method: "POST",
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: `${unsigned}.${base64url(new Uint8Array(signature))}`,
    }),
    signal: AbortSignal.timeout(10_000),
  });
  if (!response.ok) throw new Error("Messaging authorization failed");
  const result = await response.json();
  if (typeof result.access_token !== "string" || !result.access_token) {
    throw new Error("Messaging authorization returned no access token");
  }
  return result.access_token;
}

function appLink(raw: string, orderId: string | null): string | undefined {
  if (!raw) return undefined;
  const url = new URL(raw);
  if (url.protocol !== "https:" || url.username || url.password) {
    throw new Error("Notification app URL must use HTTPS");
  }
  url.hash = orderId ? `/orders/${encodeURIComponent(orderId)}` : "/profile";
  return url.toString();
}

async function send(
  delivery: Delivery,
  account: Account,
  bearer: string,
  appUrl: string,
  transport: typeof fetch,
): Promise<Result> {
  try {
    const link = appLink(appUrl, delivery.order_id);
    const response = await transport(
      `https://fcm.googleapis.com/v1/projects/${account.project_id}/messages:send`,
      {
        method: "POST",
        headers: {
          authorization: `Bearer ${bearer}`,
          "content-type": "application/json",
        },
        signal: AbortSignal.timeout(10_000),
        body: JSON.stringify({
          message: {
            token: delivery.token,
            notification: notificationCopy(delivery),
            data: { notification_id: delivery.notification_id },
            android: { notification: { tag: delivery.notification_id } },
            apns: { headers: { "apns-collapse-id": delivery.notification_id } },
            webpush: {
              notification: { tag: delivery.notification_id },
              ...(link ? { fcm_options: { link } } : {}),
            },
          },
        }),
      },
    );
    const result = await response.json().catch(() => ({}));
    if (response.ok && typeof result.name === "string") {
      return { outcome: "sent", detail: result.name };
    }

    const details = Array.isArray(result.error?.details)
      ? result.error.details
      : [];
    const code = details.find((detail: Record<string, unknown>) =>
      detail?.["@type"] ===
        "type.googleapis.com/google.firebase.fcm.v1.FcmError"
    )?.errorCode;
    if (code === "UNREGISTERED") {
      return { outcome: "invalid_token", detail: "FCM_UNREGISTERED" };
    }
    if (code === "INVALID_ARGUMENT" || code === "SENDER_ID_MISMATCH") {
      return { outcome: "discard", detail: `FCM_${code}` };
    }
    return { outcome: "retry", detail: `FCM_HTTP_${response.status}` };
  } catch {
    return { outcome: "retry", detail: "FCM_NETWORK" };
  }
}

export async function dispatch(
  request: Request,
  environment = (key: string) => Deno.env.get(key),
  transport: typeof fetch = fetch,
): Promise<Response> {
  if (request.method !== "POST") return new Response(null, { status: 405 });
  const secret = environment("BAKERY_NOTIFICATION_WORKER_SECRET") ?? "";
  const supplied = request.headers.get("x-bakery-notification-secret") ?? "";
  if (
    secret.length < 32 || supplied.length > 256 ||
    !await sameSecret(supplied, secret)
  ) {
    return new Response(null, { status: 401 });
  }

  const serviceKey = environment("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const supabaseUrl = environment("SUPABASE_URL") ?? "";
  const accountJson = environment("BAKERY_FCM_SERVICE_ACCOUNT") ?? "";
  const appUrl = environment("BAKERY_NOTIFICATION_APP_URL") ?? "";
  if (!serviceKey || !supabaseUrl || !accountJson) {
    return Response.json({ error: "Messaging is not configured" }, {
      status: 503,
    });
  }

  const rpc = async <T>(name: string, params: object): Promise<T> => {
    const response = await transport(`${supabaseUrl}/rest/v1/rpc/${name}`, {
      method: "POST",
      headers: {
        apikey: serviceKey,
        authorization: `Bearer ${serviceKey}`,
        "content-type": "application/json",
      },
      body: JSON.stringify(params),
      signal: AbortSignal.timeout(8_000),
    });
    if (!response.ok) throw new Error("Messaging database request failed");
    return await response.json();
  };

  try {
    const account = readAccount(accountJson);
    appLink(appUrl, null);
    const deliveries = await rpc<Delivery[]>(
      "claim_bakery_notification_deliveries",
      { p_limit: 20 },
    );
    if (deliveries.length === 0) return Response.json({ processed: 0 });

    const bearer = await accessToken(account, transport).catch(() => null);
    let processed = 0;
    let failed = 0;
    for (let offset = 0; offset < deliveries.length; offset += 5) {
      await Promise.all(
        deliveries.slice(offset, offset + 5).map(async (delivery) => {
          const key = {
            p_delivery: delivery.id,
            p_lease: delivery.lease_id,
            p_token: delivery.token,
          };
          try {
            const active = await rpc<boolean>(
              "bakery_notification_delivery_active",
              key,
            );
            if (!active) return;
            const result: Result = bearer
              ? await send(delivery, account, bearer, appUrl, transport)
              : { outcome: "retry", detail: "FCM_AUTHORIZATION" };
            if (
              await rpc<boolean>("finish_bakery_notification_delivery", {
                ...key,
                p_result: result.outcome,
                p_detail: result.detail,
              })
            ) processed += 1;
          } catch {
            // Let the lease expire for this delivery so the others can finish.
            failed += 1;
          }
        }),
      );
    }
    return Response.json(
      { processed, failed, provider_authorized: bearer !== null },
      { status: failed || !bearer ? 502 : 200 },
    );
  } catch {
    // Device tokens, customer data and provider error bodies never enter logs.
    return Response.json({ error: "Unable to process messaging queue" }, {
      status: 502,
    });
  }
}
