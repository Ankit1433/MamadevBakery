"use strict";
const statusMessage = document.getElementById("status");
const amountLabel = document.getElementById("amount");
const pay = document.getElementById("pay");
const orders = document.getElementById("orders");
const ticket = window.location.hash.slice(1);
// Fragments are not sent to the host. Remove the short-lived capability
// before loading any third-party script.
window.history.replaceState(null, "", window.location.pathname);

function secureUrl(value) {
  const url = new URL(value);
  if (url.protocol !== "https:" &&
      !(url.protocol === "http:" && ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname))) {
    throw new Error("Invalid endpoint");
  }
  if (url.username || url.password) throw new Error("Invalid endpoint");
  return url;
}

function loadCheckoutScript() {
  return new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = "https://checkout.razorpay.com/v1/checkout.js";
    script.referrerPolicy = "no-referrer";
    script.onload = resolve;
    script.onerror = reject;
    document.head.appendChild(script);
  });
}

async function prepare() {
  if (!/^[a-f0-9]{64}$/.test(ticket)) throw new Error("Invalid checkout");
  const configResponse = await fetch("./razorpay-public-config.json", {
    cache: "no-store", credentials: "same-origin", referrerPolicy: "no-referrer",
  });
  if (!configResponse.ok) throw new Error("Checkout is unavailable");
  const config = await configResponse.json();
  const endpoint = secureUrl(config.api_url);
  if (endpoint.search || endpoint.hash ||
      !endpoint.pathname.endsWith("/razorpay-checkout")) {
    throw new Error("Invalid endpoint");
  }
  const response = await fetch(endpoint, {
    method: "POST", cache: "no-store", credentials: "omit", referrerPolicy: "no-referrer",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ action: "intent", ticket }),
  });
  if (!response.ok) throw new Error("The checkout session expired");
  const details = await response.json();
  const back = secureUrl(details.storefront_url);
  const callback = secureUrl(details.callback_url);
  const expires = Date.parse(details.expires_at);
  if (
    back.origin !== location.origin || callback.origin !== endpoint.origin ||
    callback.pathname !== endpoint.pathname || callback.search !== "?action=callback" ||
    !/^rzp_(test|live)_[A-Za-z0-9]{1,80}$/.test(details.key_id) ||
    !/^order_[A-Za-z0-9]{1,80}$/.test(details.provider_order_id) ||
    !Number.isSafeInteger(details.amount) || details.amount <= 0 ||
    !(expires > Date.now())
  ) throw new Error("Checkout could not be verified");

  orders.href = back.href;
  const whole = Math.trunc(details.amount / 100).toLocaleString("en-IN");
  const paise = String(details.amount % 100).padStart(2, "0");
  amountLabel.textContent = `₹${whole}.${paise}`;
  amountLabel.hidden = false;
  const test = details.mode === "test";
  statusMessage.textContent = test
    ? "Test mode. Use Razorpay test payment details."
    : "Your stock is reserved until the time shown in your order.";
  await loadCheckoutScript();
  pay.hidden = false;
  pay.onclick = () => {
    if (Date.now() >= expires) {
      pay.hidden = true;
      statusMessage.textContent = "Your reservation expired. Return to Orders.";
      return;
    }
    const expireAfter = Math.max(1, Math.ceil((expires - Date.now()) / 1000));
    const options = {
      key: details.key_id,
      order_id: details.provider_order_id,
      amount: details.amount,
      currency: "INR",
      name: "Smart Bakery",
      callback_url: callback.href,
      timeout: expireAfter,
      modal: {
        ondismiss: () => {
          pay.disabled = false;
          statusMessage.textContent = "Payment window closed. You can try again while the reservation is active.";
        },
      },
    };
    if (details.method === "upi") {
      options.config = {
        display: {
          blocks: { upi: { name: "UPI", instruments: [{ method: "upi" }] } },
          sequence: ["block.upi"],
          preferences: { show_default_blocks: false },
        },
      };
    }
    try {
      pay.disabled = true;
      const checkout = new window.Razorpay(options);
      checkout.on("payment.failed", () => {
        statusMessage.textContent = "Payment could not be completed. Check your payment details and try again.";
      });
      checkout.open();
    } catch {
      pay.disabled = false;
      statusMessage.textContent = "Could not open the payment window. Try again from Orders.";
    }
  };
}

prepare().catch(() => {
  statusMessage.textContent = "This payment session is unavailable. Return to Orders to resume a pending payment.";
});
