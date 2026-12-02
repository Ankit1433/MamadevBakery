import { dispatch } from "./handler.ts";

Deno.test("worker checks its secret and records a mocked FCM acknowledgement", async () => {
  const secret = "local-worker-test-secret-000000000000";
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
  const previous = Object.fromEntries(
    Object.keys(configuration).map((key) => [key, Deno.env.get(key)]),
  );
  const liveFetch = globalThis.fetch;
  let completion: Record<string, unknown> | undefined;
  let calls = 0;

  try {
    Object.entries(configuration).forEach(([key, value]) =>
      Deno.env.set(key, value)
    );
    globalThis.fetch = (resource, init) => {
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

    const makeRequest = (key: string) =>
      new Request("http://localhost/", {
        method: "POST",
        headers: { "x-bakery-notification-secret": key },
      });
    if ((await dispatch(makeRequest("wrong"))).status !== 401 || calls !== 0) {
      throw new Error("An unauthenticated worker request reached a dependency");
    }
    const response = await dispatch(makeRequest(secret));
    if (
      response.status !== 200 || (await response.json()).processed !== 1 ||
      completion?.p_lease !== "lease" || completion?.p_result !== "sent"
    ) throw new Error("Worker did not complete the claimed send");
  } finally {
    globalThis.fetch = liveFetch;
    Object.entries(previous).forEach(([key, value]) => {
      if (value === undefined) Deno.env.delete(key);
      else Deno.env.set(key, value);
    });
  }
});
