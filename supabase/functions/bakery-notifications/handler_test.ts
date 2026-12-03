import { dispatch } from "./handler.ts";

const secret = "local-worker-test-secret-000000000000";

function workerRequest(key = secret): Request {
  return new Request("http://localhost/", {
    method: "POST",
    headers: { "x-bakery-notification-secret": key },
  });
}

async function testEnvironment(): Promise<(key: string) => string | undefined> {
  const credentials = await crypto.subtle.generateKey(
    {
      name: "RSASSA-PKCS1-v1_5",
      modulusLength: 2048,
      publicExponent: new Uint8Array([1, 0, 1]),
      hash: "SHA-256",
    },
    true,
    ["sign", "verify"],
  );
  const privateKey = new Uint8Array(
    await crypto.subtle.exportKey("pkcs8", credentials.privateKey),
  );
  const account = {
    project_id: "bakery-fcm-test",
    client_email: "local@example.invalid",
    private_key: btoa(String.fromCharCode(...privateKey)),
  };
  const configuration: Record<string, string> = {
    BAKERY_NOTIFICATION_WORKER_SECRET: secret,
    BAKERY_FCM_SERVICE_ACCOUNT: JSON.stringify(account),
    BAKERY_NOTIFICATION_APP_URL: "https://bakery.example.invalid/",
    SUPABASE_URL: "https://supabase.example.invalid",
    SUPABASE_SERVICE_ROLE_KEY: "local-service-role-test",
  };
  return (key: string) => configuration[key];
}

Deno.test("worker checks its secret and records a mocked FCM acknowledgement", async () => {
  const environment = await testEnvironment();
  let completion: Record<string, unknown> | undefined;
  let calls = 0;
  const transport: typeof fetch = (resource, init) => {
    calls += 1;
    const url = (resource as string).toString();
    const body = (init as { body?: unknown } | undefined)?.body;
    const payload = JSON.parse(typeof body === "string" ? body : "{}");
    if (url.endsWith("/claim_bakery_notification_deliveries")) {
      return Promise.resolve(Response.json([{
        id: 23,
        lease_id: "lease",
        token: "local-test-token",
        language: "gu",
        order_status: "preparing",
        order_id: "order-id",
        notification_id: "notice-id",
      }]));
    }
    if (url.endsWith("/bakery_notification_delivery_active")) {
      return Promise.resolve(Response.json(true));
    }
    if (url === "https://oauth2.googleapis.com/token") {
      return Promise.resolve(
        Response.json({ access_token: "local-provider-token" }),
      );
    }
    if (url.startsWith("https://fcm.googleapis.com/")) {
      if (
        payload.message.notification.title !== "બેકરી ઓર્ડરની માહિતી" ||
        payload.message.notification.body !==
          "બેકરી તમારો ઓર્ડર તૈયાર કરી રહી છે." ||
        payload.message.data.notification_id !== "notice-id" ||
        payload.message.android.notification.tag !== "notice-id" ||
        payload.message.webpush.fcm_options.link !==
          "https://bakery.example.invalid/#/orders/order-id"
      ) {
        throw new Error(
          "The localized notification did not carry the expected data",
        );
      }
      return Promise.resolve(
        Response.json({ name: "projects/bakery-fcm-test/messages/mock" }),
      );
    }
    if (url.endsWith("/finish_bakery_notification_delivery")) {
      completion = payload;
      return Promise.resolve(Response.json(true));
    }
    return Promise.reject(new Error("Unexpected outbound request"));
  };

  if (
    (await dispatch(workerRequest("wrong"), environment, transport)).status !==
      401 || calls !== 0
  ) {
    throw new Error("An unauthenticated worker request reached a dependency");
  }
  const response = await dispatch(workerRequest(), environment, transport);
  if (
    response.status !== 200 || (await response.json()).processed !== 1 ||
    completion?.p_lease !== "lease" || completion?.p_result !== "sent"
  ) throw new Error("Worker did not complete the claimed send");
});

Deno.test("worker stops revoked alerts, isolates failed jobs and opens localized optional alerts in the inbox", async () => {
  const environment = await testEnvironment();
  const messages: string[] = [];
  const completion: number[] = [];
  const transport: typeof fetch = (resource, init) => {
    const url = String(resource);
    const body = init?.body;
    const payload = JSON.parse(typeof body === "string" ? body : "{}");
    if (url.endsWith("/claim_bakery_notification_deliveries")) {
      return Promise.resolve(Response.json(
        ["promotion", "promotion", "birthday", "promotion"].map(
          (order_status, index) => ({
            id: index + 1,
            lease_id: "lease",
            token: "token",
            language: "hi",
            order_status,
            order_id: null,
            notification_id: `notice-${index + 1}`,
          }),
        ),
      ));
    }
    if (url.endsWith("/bakery_notification_delivery_active")) {
      if (payload.p_delivery === 1) {
        return Promise.resolve(Response.json(false));
      }
      if (payload.p_delivery === 2) {
        return Promise.resolve(new Response(null, { status: 503 }));
      }
      return Promise.resolve(Response.json(true));
    }
    if (url === "https://oauth2.googleapis.com/token") {
      return Promise.resolve(Response.json({ access_token: "mock-token" }));
    }
    if (url.startsWith("https://fcm.googleapis.com/")) {
      const message = payload.message;
      const id = message.data.notification_id;
      const title = id === "notice-3" ? "जन्मदिन की याद" : "बेकरी का ऑफ़र";
      if (
        (id !== "notice-3" && id !== "notice-4") ||
        message.notification.title !== title ||
        message.webpush.fcm_options.link !==
          "https://bakery.example.invalid/#/profile"
      ) throw new Error("An optional alert had the wrong recipient or route");
      messages.push(id);
      return Promise.resolve(Response.json({ name: "mock-provider-id" }));
    }
    if (url.endsWith("/finish_bakery_notification_delivery")) {
      if (payload.p_result === "sent") completion.push(payload.p_delivery);
      return Promise.resolve(Response.json(true));
    }
    return Promise.reject(new Error("Unexpected outbound request"));
  };
  const response = await dispatch(workerRequest(), environment, transport);
  const report = await response.json();
  if (
    response.status !== 502 || report.processed !== 2 || report.failed !== 1 ||
    completion.sort().join(",") !== "3,4" ||
    messages.sort().join(",") !== "notice-3,notice-4"
  ) {
    throw new Error("A failed or revoked delivery disrupted the batch");
  }
});
