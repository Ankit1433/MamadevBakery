# Smart Bakery production launch checklist

## Release approval

- [ ] Choose the staging and production Supabase projects and record which project each build uses.
- [ ] Confirm the final trading name, pickup address, opening hours, contact number, delivery terms, receipt text and privacy notice with the shop owner.
- [ ] Agree on the production domain, hosting provider, operating costs, and deployment window before provisioning or publishing anything.
- [ ] Confirm who can enable sales, run shop close, refund customers, rotate credentials and recover the database.

## Supabase

- [ ] Back up staging and production before schema changes. Run all migrations against a restored copy and perform the recovery drill.
- [ ] Configure hosted Auth site and redirect URLs, email delivery and account recovery. Verify confirmation and unauthorised admin access from separate browser sessions.
- [ ] Supply the public HTTPS project URL and publishable client key to the app. Require a connected backend for a production build. Store private keys only in their provider's server secret store.
- [ ] Create staff identities individually and grant the approved staff role from the database administration interface.
- [ ] Verify the storefront's accepting-orders switch, product and expiry data, delivery fees, minimums, society slots and promotion flags.
- [ ] Keep product image access public and transactional/customer tables restricted to their intended owners or staff.

## Payments

- [ ] Provision the Razorpay test account, test key ID and secret, and a test webhook signing secret. Configure the storefront, checkout and callback HTTPS URLs.
- [ ] Test checkout success, customer cancellation, a failed attempt, retry before expiry, invalid signatures, expired reservations, reconciliation after an interrupted browser session and refunds.
- [ ] Protect and schedule the reconciliation endpoint with its own secret. Monitor gateway captures and refunds that still need staff review.
- [ ] Keep the production payment flag disabled until the test evidence is accepted. Request separate approval before using live keys, publishing a production webhook or making any live transaction.

## Customer notifications

- [ ] Configure the Firebase project and app identifiers for each supported platform. Store the delivery service credential only in the Edge Function secret store.
- [ ] For iOS push, configure the Apple signing team and APNs key or certificate in Firebase. For Web push, configure the HTTPS origin, service worker, and public VAPID key if supported.
- [ ] Exercise opt-in, opt-out, sign-out, token rotation and all supported order status messages on actual devices. Confirm the WhatsApp number belongs to the shop.

## Shop and builds

- [ ] Verify scanner fallback, checkout while the shop is closed, partial failures in receiving and import, retail receipts, cash collection and an IST daily close on staging.
- [ ] Use a release signing keystore and upload key for Android. Verify signed APK and AAB outputs and run a checkout and camera/notification smoke test on affordable hardware.
- [ ] Build and sign iOS with Xcode and the intended bundle identifier. Verify permissions and checkout on a device. The bundled Firebase dependencies require iOS 15 or later.
- [ ] Run static analysis, Flutter tests, PostgreSQL role and concurrency regressions, browser checkout and the web size check. Record the artifact version and roll-back version.

## Go-live and recovery

- [ ] Verify the production frontend manifest, HTTPS redirects, security headers, checkout page, scheduled functions and connection to the correct backend.
- [ ] Set backup retention, error and queue alerts, and the named operator who can pause checkout or restore service. Verify that a backup can actually be restored.
- [ ] Review unresolved feature and verification entries in the implementation tracker. Enable only the features that passed staging acceptance.
- [ ] Obtain explicit approval for the public launch and any charge or live transaction.
