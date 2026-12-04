# Smart Bakery production launch checklist

## Release approval

- [ ] Choose the staging and production Supabase projects and record which project each build uses.
- [ ] Confirm the final trading name, pickup address, opening hours, contact number, delivery terms, receipt text and privacy notice with the shop owner.
- [ ] Agree on the production domain, hosting provider, operating costs, and deployment window before provisioning or publishing anything.
- [ ] Confirm who can enable sales, run shop close, refund customers, rotate credentials and recover the database.

## Supabase

- [ ] Back up staging and production before schema changes. Run all migrations against a restored copy and perform the recovery drill.
- [ ] Configure hosted Auth site and redirect URLs, email delivery and account recovery. Verify confirmation and unauthorised admin access from separate browser sessions.
- [ ] Review the staging migration plan against the project’s applied history. Keep staging credentials scoped to the `staging` environment and verify the public catalogue and order-isolation checks after applying.
- [ ] Supply the public HTTPS project URL and publishable client key to the app. Require a connected backend for a production build. Store private keys only in their provider's server secret store.
- [ ] Create staff identities individually and grant the approved staff role from the database administration interface.
- [ ] Verify the storefront's accepting-orders switch, product and expiry data, delivery fees, minimums, society slots and promotion flags.
- [ ] Keep product image access public and transactional/customer tables restricted to their intended owners or staff.

## Payments

- [ ] Provision the Razorpay test account, test key ID and secret, and a test webhook signing secret. Configure the storefront, checkout and callback HTTPS URLs. Use the provider build helper or generate the public checkout JSON using the sample.
- [ ] Test checkout success, customer cancellation, a failed attempt, retry before expiry, invalid signatures, expired reservations, reconciliation after an interrupted browser session and refunds.
- [ ] Protect the reconciliation endpoint with `RAZORPAY_RECONCILE_SECRET` and schedule it every minute. Monitor gateway captures and refunds that still need staff review.
- [ ] Keep the production payment flag disabled until the test evidence is accepted. Request separate approval before using live keys, publishing a production webhook or making any live transaction.

## Customer notifications

- [ ] Configure the Firebase project and app identifiers for each supported platform. Set `BAKERY_FCM_SERVICE_ACCOUNT` and `BAKERY_NOTIFICATION_WORKER_SECRET` in the Edge Function secret store. Set `BAKERY_NOTIFICATION_APP_URL` to the storefront HTTPS origin if push messages should link to orders.
- [ ] For iOS push, configure the Apple signing team and APNs key or certificate in Firebase. For Web push, configure the HTTPS origin, service worker, and public VAPID key.
- [ ] Exercise opt-in, opt-out, sign-out, token rotation and all supported order status messages on actual devices. Confirm the WhatsApp number belongs to the shop.
- [ ] Verify birthday reminder consent and scheduler deduplication. Verify that a coupon announcement only reaches subscribed devices of customers who enabled promotional push.

## Shop and builds

- [ ] Read the exact migration history in the authorized staging project. Exercise the v1.4.0 upgrade from 39 to 49 in a restored copy first. Confirm the final count and the correct Edge Function revisions in the rollout record, then enable one feature at a time.
- [ ] On an affordable ARM64 phone, install over v1.2.0 using the GitHub update prompt. Verify the existing login and app data survive. Try TalkBack and large text.
- [ ] Test a held and a provisional counter draft through airplane mode, process restart and reconnect. Check a competing purchase for one remaining item, a full counter return, a credit note and daily cash close.
- [ ] Check 58 mm and 80 mm print output on the shop’s actual Android Print Service over each printer connection used. Scan a generated barcode and compare it with the catalogue.
- [ ] Reconcile one closing day against paper receipts, supplier invoices, expenses, inventory counts and Udhar balances. Check report grouping and round-tripping spreadsheet exports on the shop computer.
- [ ] Verify scanner fallback, checkout while the shop is closed, partial failures in receiving and import, retail receipts, cash collection and an IST daily close on staging.
- [ ] Test customer password recovery and deletion with expendable accounts. Verify order and inventory history, privacy redaction and staff access from separate accounts.
- [ ] Test a supplier purchase order, exact-batch disposal, a society delivery batch, proof of handoff and delivery contribution with staging data.
- [ ] Use a release signing keystore and upload key for Android. Verify signed APK and AAB outputs and run a checkout and camera/notification smoke test on affordable hardware.
- [ ] Build and sign iOS with Xcode and the intended bundle identifier. Verify permissions and checkout on a device. The bundled Firebase dependencies require iOS 15 or later.
- [ ] Run static analysis, Flutter tests, PostgreSQL role and concurrency regressions, browser checkout and the web size check. Record the artifact version and roll-back version.


## v1.4.0 hosted and physical acceptance

| Check | How to verify |
| --- | --- |
| Same-signature update | On an affordable ARM64 Android phone with v1.3.0, open the shop, use the GitHub update prompt, verify version 1.4.0 build 6, then confirm the existing sign-in and saved data survive. Repeat with large text and TalkBack. |
| Interrupted counter session | Hold a sale, disconnect before synchronization, close the app, reopen it and reconnect. Confirm a single order, charge and stock movement. Test a competing checkout against the last item. |
| Returns and drawer | Return part of an item line, attempt to exceed the original quantity in another staff session, and compare the credit note with the daily cash close. Check both directions of a paid exchange and test store credit and Udhar against the correct customer. |
| Staff roles and approvals | Test owner, cashier and inventory accounts. Check restricted operations, deactivation, staff audit, exact approval, one-use replay rejection and owner self-lockout prevention. |
| Mixed tender and cash close | Use a marked transaction with cash and UPI, confirm payment in the shop app, verify received amount and change, then reconcile a partial return and the drawer. |
| Units, invoices and receipts | Compare pack and base quantities and actual stock. Check receipt and credit note output on the shop printer. Review GST and HSN settings and wording with a qualified professional before commercial use. |
| Growth and privacy | Use two confirmed customer accounts. Verify individual baskets, settlement, and permission boundaries. Verify opt-out suppresses cart reminders. Test payment-provider behavior only during an approved test window. |
| Onboarding and inventory | Preview a product import and opening stock, verify failures do not leave partial rows, and reconcile imported batches to a physical count. Walk a shop owner through setup in their preferred language. |
| Analytics and localization | Compare one day with the till and invoices, set a daily target, inspect insufficient-history messages, and walk through customer and shop workflows in English, Gujarati and Hindi. |
| Connectivity and hardware | Test queued actions over slow Wi-Fi and mobile data, cold restart offline, camera/manual barcode fallback, and 58 mm and 80 mm print output on installed hardware. |
| Operator changes | Verify the restore drill and rollback plan, use disposable test accounts, and record evidence before enabling a payment provider, notifications, hosted backups or public Web hosting. |

## Go-live and recovery

- [ ] Verify the production frontend manifest, HTTPS redirects, security headers, checkout page, scheduled functions and connection to the correct backend.
- [ ] Set backup retention, error and queue alerts, and the named operator who can pause checkout or restore service. Verify that a backup can actually be restored.
- [ ] Record checksums and the source revision for each distributable artifact. Verify the preceding compatible app and function revision can be restored.
- [ ] Review unresolved feature and verification entries in the implementation tracker. Enable only the features that passed staging acceptance.
- [ ] Obtain explicit approval for the public launch and any charge or live transaction.

## External credentials and operator inputs

| Service | Required for |
| --- | --- |
| Supabase project reference, HTTPS API URL, publishable key and authorised database and administration access | Staging and production, migrations and staff provisioning |
| Supabase Auth SMTP credentials and sender domain | Production confirmation and account recovery |
| Razorpay merchant account, test key pair, webhook secret, scheduler secret, and registered HTTPS URLs | Staging checkout, expiry and refund verification. Live-mode keys require a separate approved activation |
| Firebase app IDs, public API keys, project and sender IDs, public Web VAPID key, service-account JSON and dedicated worker secret | Push opt-in and approved provider delivery |
| Apple signing team, distribution certificate and profile, and APNs key for push | iOS build signing and push delivery |
| Permanent Android application ID and Play upload signing keystore | Signed APK and AAB distribution |
| Hosting account or existing OCI instance, DNS domain and TLS provisioning access | Approved public hosting |
| Protected backup location with recovery access | Scheduled backup and an operator-run recovery drill |
