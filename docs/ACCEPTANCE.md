# Mamadev Bakery acceptance report

This report covers the 1.1.0 staging release. The integrated update is intended for the existing Supabase project. The operator confirmed the original staging setup with 14 migrations and 12 products. The new migrations, hosted Edge Functions, customer orders and staff workflows still require acceptance on that project.

| Feature | Implementation and local evidence | Remaining staging or launch check |
| --- | --- | --- |
| Registration and sign-in | Implemented. Local GoTrue and PostgREST accepted account registration, password sign-in and creation of the customer profile. | Configure the hosted Auth Site URL and SMTP. Confirm a customer can receive email and sign in on a phone. |
| Password recovery | Implemented through the Web storefront. Local GoTrue and Mailpit delivered the email, accepted the PKCE callback and allowed sign-in with the new password. | Verify the exact HTTPS recovery redirect and email delivery on the hosted project. Native customers can use the Web recovery page. |
| Privacy and account deletion | Implemented for eligible customers with fresh password authentication. PostgreSQL and local Auth verified removal, financial-record retention, denial for ineligible callers, and rejected sign-in after deletion. | Exercise an expendable staging account before enabling real registrations. Confirm the shop’s privacy and retention policy. |
| Product browsing, search and cart | Implemented, including persistent cart and responsive catalogue. Unit, widget and Chromium checks exercise search, mobile cart and checkout. | Verify real product data and performance on affordable Android devices. |
| Addresses, cash pickup and COD | Implemented. Local auth/API and headless browser checks cover addresses, locality and minimum, server-validated totals, and customer order visibility. | Complete one cash pickup and one COD order with dedicated staging accounts. |
| Order tracking and repeat purchase | Implemented. Browser checks cover tracking and staff fulfillment. Completed purchases feed repeat suggestions and order history can refill the cart. | Check staff updates arrive on customer devices and verify hosted Realtime or fallback polling. |
| English, Gujarati, Hindi and accessibility | Implemented for the storefront. Existing browser and widget checks cover language switching, and a tablet profile widget check covers larger text. | Test TalkBack, actual Android font scaling and translations with shop users. |
| WhatsApp and PWA | Implemented behind the shop's configured contact number and the browser's installation support. Local Web checks cover offline fallback and layout. | Confirm the phone number, HTTPS origin, install prompts and offline behavior on intended devices. |
| Coupons and promotions | Implemented with validity rules, minimums, redemption limits and margin floor based on known merchandise cost. SQL checks cover concurrent redemption and below-cost checkout rejection. | Test approved promos with the real cost data before activating them. |
| Bundles and festival hampers | Ready-made hampers can use stocked combo recipes. PostgreSQL tests cover concurrent component allocation. Date-specific hamper requests can be reviewed as enquiries. | Create the shop’s recipes and confirm custom enquiry terms. |
| Frequently purchased items and recommendations | Implemented from the signed-in customer’s paid, completed orders and in-stock catalogue data. SQL fixtures cover ownership and result filtering. | Test accounts with realistic completed order history. |
| Loyalty and referrals | Points accrue on qualifying orders and reverse on refund. Regression tests exercise eligibility and replay protection. | Confirm business terms. Checkout points redemption is outside the current flow. |
| Weekly orders | Implemented for approved recurring cash plans. SQL checks cover generation, deduplication and staff control. | Configure a staging scheduler and verify a due order and cancellation before enabling. |
| Birthday cake, office snack and bulk enquiries | Implemented as dated enquiries with staff follow-up. Backend validation and workflow fixtures cover request ownership and status. | Verify the shop’s quoting and confirmation process. |
| Birthday reminders | Implemented with optional saved month/day, withdrawal, annual deduplication and an in-app inbox. SQL tests cover the scheduler and withdrawal. FCM delivery is provider-mocked. | Schedule the staging job and verify real delivery and opt-out. |
| Counter billing, receipts and barcode | Implemented with shared stock, PDF receipts and keyboard scanner support. A connected staff browser completed a local counter sale and downloaded a valid PDF. Native camera scanning requires the client flag and camera permission. | Verify the shop scanner, camera, printer and sharing on actual hardware. |
| Suppliers, purchase orders and invoice receiving | Implemented and tested locally for authorization, idempotency and atomic stock updates. A purchase order accepts one matching invoice in full. Direct invoice receiving covers separate partial shipments. | Test one end-to-end order and receipt with the shop’s purchase data. |
| Stock, expiry, waste, CSV | Implemented. Local regression checks cover batch-level adjustments, exact-batch disposal, import rollback and stock races. Inventory and sales CSV escape spreadsheet formula text. | Verify supplier costs, expiry handling, CSV import and exports using a staging copy of the catalogue. |
| Cash drawer, daily closing and product margin | Implemented. SQL and widget checks cover cash reconciliation, adjustment history, discount allocation and profit. | Reconcile a full Surat business day with staff test accounts. |
| Delivery zones, windows and society capacity | Implemented. SQL checks cover delivery eligibility, fees and simultaneous slot claims. | Verify service areas and slot capacity for Udhna Teen Rasta and surrounding neighbourhoods. |
| Dispatch, proof of delivery and contribution | Implemented with a manual courier adapter, staff batching, owner-visible tracking, timestamped staff handoff attestation and contribution reports. SQL and a 390 px widget test exercise dispatch and proof. | Run a staged handoff and check staff and customer views. An external courier adapter requires provider access. |
| Razorpay checkout, retries, webhooks and refunds | Implemented behind flags. Mock provider and PostgreSQL tests cover pricing, signatures, idempotency, reservations, expiry and refund reconciliation. | Deploy the Edge Functions and verify real Razorpay test checkout, callbacks, refunds, and expiry scheduling. |
| FCM order updates and promotional offers | Implemented behind flags. SQL and mocked tests cover order lifecycle alerts, separate offer consent, campaign deduplication and rechecking consent before send. | Deploy the notification worker, configure Firebase and verify real opt-in, opt-out, tokens and delivery on each platform. |
| Staff role enforcement and data isolation | Server-enforced. Local PostgreSQL and PostgREST tests use automatic API table grants turned off and check access across two customers and a staff account. | Create named staging staff accounts and repeat the isolation checks after deployment. |
| Database backup, recovery and rollback | A local backup/restore drill exercises preserved orders, inventory and permissions. Staging rollout has a dry-run option and requires operator backup confirmation before apply. | Take a staging backup and perform a restore and rollback drill against the provider configuration. |
| Web, Docker, HTTPS and Android | Web build and Android release outputs are staging artifacts. Versioned source, configuration and publication procedures are documented. | Verify hosting, TLS, domain, device installation and the full staging workflow. Android store distribution requires the permanent owner-controlled signing key. |
| iOS | Project and build instructions prepared. | Build and sign on macOS/Xcode with the shop’s Apple team and test on a device. |

## Running the checks

Use the committed Flutter lockfile and the commands in the QA guide. The browser tests cover cash pickup, cash delivery, and staff fulfillment and settlement. PostgreSQL 17 exercises the migration set with real lock contention across independent sessions. The Edge Function tests use payment and messaging fixtures. The staging read-only smoke checks are separate from authenticated purchase and fulfillment acceptance. [QA guide](QA.md)

## Integrated verification results

| Check | Result |
| --- | --- |
| Flutter analyzer and tests | Zero analyzer findings and 30 passing unit and widget tests with Flutter 3.41.6. |
| Chromium acceptance | Cash pickup and tracking, cash delivery with a saved address, and staff fulfillment and settlement passed. Connected browser tests covered sign-in, order history and a counter sale with a PDF receipt using local GoTrue and PostgREST. Other connected browser checks completed Web password recovery with Mailpit and account deletion. |
| PostgreSQL and HTTP API | All 21 migrations and regression fixtures passed. Contention tests covered the last stock unit, combo components, coupon limit and society slot. The PostgREST smoke verified explicit grants, buyer isolation and staff-only writes. The backup restore and an incremental 14-to-21 upgrade preserved existing orders and stock. |
| Edge Function tests | Ten passed with simulated providers. These include Razorpay and Firebase request fixtures. |
| Connected Web release | The initial Dart bundle measured 1,039,505 bytes gzip against a 1,048,576-byte limit. Archive integrity and the unprivileged container smoke checks passed. |
| Android staging APK and AAB | Signed 1.1.0 build 2 with the prior staging test certificate. APK signature and 16 KiB alignment checks passed for ARM64. AAB signature, manifest and bundletool validation passed for ARM64, ARMv7 and x86-64. Both require Android 7 or later. Coupons and camera controls are enabled. Physical checkout, scanner testing and Play Console acceptance remain pending. |
| GitHub Actions | The Flutter/browser/runtime, PostgreSQL/recovery and Edge Function jobs passed for the integrated work-branch revision. [GitHub Actions run](https://github.com/Ankit1433/MamadevBakery/actions/runs/47045913946) |
| iOS build | Build instructions prepared. Linux lacks macOS, Xcode and the distribution signing profile. |

The migration upgrade and release builds are ready for staging acceptance. Production readiness depends on the named hosted, provider and device checks, plus operator approval. [Staging deployment](DEPLOYMENT.md#roll-out-to-the-existing-supabase-staging-project)

## Hosted staging rehearsal

The versioned staging rollout script passed project and history guards, missing-backup rejection and ordered deployment checks with local CLI fixtures. A disposable database backup passed the restore verifier and wrong-project and tampering checks. The connected cash runner passed all four marked records with local GoTrue and PostgREST, including address and order isolation, deduction and cancellation restoration. The Web artifact passed local TLS and callback query logging checks. Scheduler setup passed a repeated-install test against PostgreSQL Cron-shaped fixtures.

The hosted run still needs the operator’s Supabase connection, a verified backup from the actual project and separate test accounts. Hosted Auth email, HTTPS certificate trust, active scheduler jobs, real test providers and the Android hardware checks require their corresponding environments. [Staging operator runbook](STAGING_RUNBOOK.md)

## External setup before launch

- Provide protected access to the existing staging Supabase project, verify a backup, then apply the incremental migrations without sample seed, deploy the Edge Functions and configure Auth URLs, sender and staff accounts.
- Provide Razorpay test credentials and test webhook and scheduler secrets to accept online payments in staging. Configure the public HTTPS checkout and callback origins. Use separate authorization for live activation.
- Provide Firebase platform configuration, FCM server credentials, and an APNs key where iOS push is required. Configure the notification and birthday reminder jobs and confirm opt-in behavior on devices.
- Confirm the trading name, location, WhatsApp number, delivery coverage, pricing, products and stock. Choose the production HTTPS host and a backup and monitoring owner. Provide Android distribution signing and the Apple signing team when those channels are needed. [Production checklist](LAUNCH_CHECKLIST.md)
