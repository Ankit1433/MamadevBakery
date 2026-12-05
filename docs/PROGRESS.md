# Smart Bakery implementation tracker

## Integration plan and ownership

| Sequence | Workstream | Result |
| --- | --- | --- |
| 1 | Lead and shared contracts | Established Flutter platform targets, integer-paise domain models, Riverpod providers, route contracts, shared styles and repository interfaces. Created one Git worktree for each specialist. |
| 2 | Customer application | Integrated responsive home, search, categories, details, persistent cart, address book, pickup and delivery checkout, account screens, tracking and repeat purchases. |
| 2 | Supabase backend | Integrated five migrations, seed data, Auth profile and staff roles, RLS, catalogue, inventory allocation, validated pricing, checkout, fulfillment, stock history and product image policies. |
| 2 | Staff application | Integrated role-protected English and Gujarati console, catalogue and image editing, stock adjustments and movement history, zone configuration, fulfillment and dispatch, sales reporting, and counter billing. |
| 2 | QA | Integrated Flutter unit, widget and browser tests, PostgreSQL access and concurrency checks, and a web asset budget. |
| 3 | Lead integration | Wired persistent demo and Supabase adapters into the same application, integrated each feature commit, and documented local and hosted setup. |

The customer and admin screens use `BakeryRepository` through Riverpod. GoRouter serves the storefront and staff entry points from one app. Supabase owns checkout prices, minimum order checks, role checks, order transitions and stock allocations. Counter and online orders lock the same product rows before consuming batches in expiry order. Demo mode uses a serialized, durable local snapshot.

## Phase 1 acceptance

- A customer can browse the sample catalogue, sign in, place a cash pickup or local delivery order, and see it in order tracking.
- Staff can edit catalogue metadata and delivery zones, adjust stock by batch, inspect stock movement history, process orders and record cash collection.
- Counter billing creates a paid receipt and uses the same inventory as customer checkout. Sales views report revenue and estimated gross profit separately.
- Confirmed by Flutter analysis and 18 unit and widget tests, including address creation and delivery checkout. PostgreSQL 17 regression checks applied all five migrations and the seed, then verified authorization, server-calculated pricing, order retries, cancellation, stock history, captured payment idempotency and an actual competing pickup/counter transaction.

The Web release built with Flutter 3.41.6 and local renderer resources. Headless Chromium completed search, cart, cash pickup and order tracking. The release page loaded at 390 px and 1440 px with local fonts and no external requests. Chromium confirmed that the Cart, Orders and Profile controls appear in the accessibility tree on both home and catalogue routes. The web budget passed with a 934,907-byte gzip Dart bundle and 584,662 bytes of bakery images.

The local Supabase adapter passed a live GoTrue, PostgREST, Realtime and Storage smoke test. It exercised sign-in, staff roles, address upserts, delivery pricing, cash checkout, an order change received over Realtime, stock restoration and image upload and retrieval.

This Cloud environment denied access to the Flutter Android Maven artifacts. The Android build remains unverified. The iOS build requires macOS and Xcode.

## Phase 2 integration

| Workstream | Implemented |
| --- | --- |
| Payments | Razorpay order creation, hosted UPI and card checkout, scoped resume links, signature verification, inventory holds, expiry, reconciliation and full refunds |
| Growth | Coupon rules and limits, component recipes, capacity-limited society slots, free delivery thresholds, loyalty earnings and referrals, approved weekly cash plans and scheduled generation, bulk/office/celebration enquiries |
| Customer | Persisted English, Gujarati and Hindi, WhatsApp, improved address and order flows, manifest and install controls, offline fallback, consent-based push and an order inbox |
| Shop | Keyboard barcode lookup and optional native camera scanning, printable receipt PDFs, suppliers and purchasing, expiry and low-stock controls, CSV import/export, delivery contribution, cash close and storefront settings |
| Deployment and QA | Flutter and database CI, container build and smoke workflow, OCI deployment guidance, signing instructions, backup/restore drill and secure client configuration |

Loyalty and referral rewards accrue as points. Checkout does not redeem those points. Celebration and office enquiries are reviewed by staff before a booking is confirmed. Published shop hours are informational, and staff can pause customer ordering using the store switch. Web counter billing accepts keyboard scanners, while camera scanning is an optional native build feature.

## Phase 2 verification and launch blockers

- Flutter analysis and 24 tests passed. The headless Chrome suite passed the existing cash purchase and order tracking flow. The release smoke also verified Gujarati and Hindi switching, reload persistence, the PWA offline fallback, and PDF receipt download after a counter sale.
- PostgreSQL 17 applied all migrations and ran all security and business fixtures. Independent sessions verified that one transaction wins the last stock unit, combo component, coupon redemption and society slot. The backup and restore drill preserved an order, its history, stock and authorization.
- Eight Edge Function tests passed using mocked Razorpay and FCM requests. A local GoTrue and PostgREST smoke test also verified staff roles, the storefront pause, server-side coupon totals and limits, cash checkout, loyalty accrual and staff reconciliation access.
- Flutter Web built locally and passed the initial bundle budget. The unprivileged Nginx prebuilt image passed its local smoke test.
- Android release APK and AAB commands reached Gradle. Both stopped because the installed NDK lacks `source.properties`. This Cloud proxy also denied the required Flutter Maven host. Affordable Android hardware and native camera or push delivery remain unverified. iOS release needs macOS, Xcode and signing.
- Hosted Razorpay test transactions and refunds, real FCM delivery, public hosting, OCI and remote CI execution still need their designated staging or operating environments. No live credentials or public deployment were used. [Launch checklist](LAUNCH_CHECKLIST.md)

## 1.1.0 integration

The `work` branch included two README and screenshot commits after the Phase 2 handoff. The release preserves those changes, the Flutter/Supabase boundary, and the 14 original database migration files. Workstreams were developed in isolated Git worktrees and integrated using seven additive migrations.

| Workstream | Integrated changes |
| --- | --- |
| Customer | Web password recovery, account privacy and deletion, repeat purchase fallback, history-based recommendations, and a tablet text-scaling check. |
| Growth | Optional birthday reminders, dated cake and festival hamper enquiries, and coupon and combo validation against known merchandise cost. |
| Shop operations | Supplier purchase orders, atomic receipt of a matching invoice, batch-specific damaged/expired stock disposal, stock CSV, and net product revenue and margin after discounts. |
| Delivery | Staff dispatch board, same-slot society batches, manual rider or booking references, timestamped proof of handoff, and a manual courier interface. |
| Payments and notifications | Inventory expiry recovery when payment credentials are missing, independent promotional consent, eligible coupon announcements, and localized notification handling. |
| Deployment and QA | Protected manual staging workflow, read-only staging smoke checks, real local PostgREST access tests, expanded browser acceptance, migration upgrade and recovery drill. |

The operator confirmed the original hosted setup with 14 migrations and 12 sample products. The new 21-migration staging upgrade was verified locally with a pre-existing order and inventory. No migration or function deployment was made to the hosted project during this pass. Hosted staging workflows, provider dependencies and device checks are recorded in the [acceptance report](ACCEPTANCE.md).

Flutter analysis, 30 Flutter tests, three integrated browser flows, PostgreSQL regression and four checkout races, the API and recovery drill, and ten mocked provider tests passed. GitHub Actions passed on the integrated application revision. The connected Web ZIP and signed Android APK and AAB were built from application source revision `25ca430`. The AAB includes ARM64, ARMv7 and x86-64. [Verified staging downloads](https://github.com/Ankit1433/MamadevBakery/tree/release-1.1.0-assets)

## Hosted staging rollout preparation

Added one local operator command for backup capture, a checksummed restore gate, the 14-to-21 migration rollout and deployment checks for the three Edge Functions. The rollout guard and sequencing passed with CLI fixtures. The exact restore verifier recovered a disposable archive and rejected a different project reference and a tampered archive. Capturing and restoring a backup from the managed project still requires authorized access.

The cash acceptance runner passed connected pickup, cash on delivery, staff handoff and counter sales against disposable GoTrue, PostgREST and PostgreSQL. It checked order and address isolation, order retry, inventory deduction and cancellation restoration, then archived the fixture product. An unprivileged Nginx container and Caddy served the existing Web ZIP with local TLS, cache revalidation, and callback query redaction. Paused scheduler definitions passed repeated installation checks against local PostgreSQL Cron-shaped fixtures.

The hosted API was blocked by the execution environment’s network policy and no Supabase management credentials were configured. Hosted backup, rollout, Auth, HTTPS, provider and device acceptance remain pending. The staging changes affect tooling and documentation. The signed 1.1.0 application artifacts are still current. [Operator runbook](STAGING_RUNBOOK.md)

## 1.2.0 advanced staging release

Six specialist workstreams used isolated Git worktrees. The lead integrated shared Flutter configuration, Supabase migration ordering and release engineering. The repository keeps the Flutter and Supabase architecture, the Android package identity, and the GitHub update mechanism.

| Workstream | Integrated changes |
| --- | --- |
| Counter | Device-scoped held and provisional offline drafts, idempotent sync with expected-price and stock checks, full returns and credit notes, thermal PDFs and barcode labels. |
| Accounting and inventory | Partial purchase receipts, supplier and Udhar ledgers, expenses, independently approved physical counts, receipt-cost stock valuation, and validated CSV/XLSX preview. |
| Growth | Eligible cash loyalty redemption with expiry and refund reversal, campaign coupons, opt-in membership and feedback, share links and QR codes. |
| Analytics | Sales and targets, stock, margin, customer and delivery reporting, sales-history estimates, replenishment suggestions, and export. |
| Experience | Persistent appearance preference, accessible storefront actions, and responsive staff and checkout layouts. |
| Security and release | Exact 21-version baseline check, upgrade with populated fixtures, stock race regression, storage policy and upload validation coverage, and signature verification across Android versions. |

The 21-to-30 upgrade was exercised with pre-existing orders, catalogue, inventory and identities. Five independent database contention scenarios covered pickup versus counter, combos, coupons, society slots, and pickup versus offline sync. The API authorization and database recovery drills passed locally. Ten Edge Function tests used provider mocks.

The staging project remains at the operator-reported baseline until an authorized rollout. Advanced connected workflows use feature controls. Direct printer protocols, partial and exchange returns, unit conversion, store credit, shared society baskets, cart reminders, and physical device acceptance remain open. [Feature acceptance](ACCEPTANCE.md) · [Operator actions](LAUNCH_CHECKLIST.md)

Flutter analysis and all 48 unit and widget tests passed. Headless Chromium passed pickup, COD and staff fulfilment. The thermal PDF regression verified both roll sizes, and XLSX regressions covered leading zeros and rejection of formulas, macros and external links.

## 1.3.0 functional completion

Five specialists implemented retail operations, growth, experience, analytics, and reliability in isolated Git worktrees. The lead integrated shared locale, feature toggles, profile and dashboard wiring, and release tooling.

- The nine additive migrations preserve the original 21 versions and all 30 versions in v1.2.0. Two guarded release scripts converge on the same 39-version schema.
- Advanced counter tools cover item-level returns, cash exchanges, integer unit conversion, approved Udhar and store-credit tenders, and invoice metadata. Saved request IDs survive interrupted responses.
- Growth adds separately owned society orders, category-independent membership discount caps, referral eligibility checks, consented inbox reminders, and provider-disabled online loyalty support.
- Staff set up the shop from Overview, preview opening stock, receive workflow help, and choose English, Gujarati or Hindi. Owner summaries add date-specific revenue and margin targets plus actual and estimated performance.
- Release checks include archive restore, migration-history verification, and stronger Android update version validation. [Feature evidence and remaining checks](ACCEPTANCE.md#functional-staging-release-130)

Local verification passed for 55 Flutter tests and ten mocked Edge Function tests. PostgreSQL verified both SQL upgrade paths, real lock contention, disconnected retail retries, HTTP access controls and a populated backup and recovery drill.

## 1.4.0 Business Edition

Six specialist agents used isolated Git worktrees. The lead coordinated contracts, staged schema and release engineering. Work includes a permission-aware Simple mode, mixed counter money flows, guarded staff access and approvals, business reporting and reminder drafts, product intelligence, and separate hosted and local evidence. [Staff quick guide](STAFF_QUICK_GUIDE.md) · [Staff permission matrix](PERMISSIONS.md)

## 1.4.0 hosted staging acceptance

The operator reported 49 hosted migrations and granted three dedicated QA staff roles. Hosted sign-in, permissions, pickup, COD, staff fulfillment, cash counter billing, server pricing, concurrent checkout, barcode onboarding, stock-count review and partial receiving passed. Synthetic inventory was reduced to zero and completed fixture records were retained for reconciliation. A fresh local PostgreSQL run passed upgrade, API, concurrency and restore checks. Feature-gated transactions, deeper browser workflows, physical-device checks, providers and public HTTPS remain open. [Hosted acceptance report](HOSTED_ACCEPTANCE.md)

Approved temporary flag windows verified hosted cash/card and cash/Udhar receipts, partial refunds, exchanges, membership pricing, loyalty redemption and reversal, and separately owned society cash orders. The fixture stock, net cash and temporary Udhar exposure were cleared. The original staging flags were restored and verified. The loyalty acceptance helper now verifies balances through the customer RPC and checks denial of direct ledger access. Hosted spending from a positive store credit balance remains pending. [Hosted acceptance report](HOSTED_ACCEPTANCE.md)

The hosted Chromium sign-in and role-menu smoke now passes for all five dedicated accounts. The test harness stops outbound WebSockets without a synchronous close, enters credentials in the focused Flutter input, and waits for the signed-in profile. Rechecked the v1.4.0 Web artifact with local HTTPS and its Auth callback proxy rule, signed Android APK and AAB, and the APK referenced by the published update feed. The rollback-only financial and single-plan SQL passed twice on a local 49-migration database. Its hosted execution, provider setup and device checks remain open. [Hosted acceptance report](HOSTED_ACCEPTANCE.md)

The operator ran the rollback-only acceptance SQL in hosted staging and reported a pass for store credit, supplier payment, expense, cash closing and one recurring plan. The test records rolled back. Actual Cron scheduling and delivery remain separate. [Hosted acceptance report](HOSTED_ACCEPTANCE.md)

Hosted Chromium passed English, Gujarati and Hindi search, cart, pickup quotes, repeat ordering, locale persistence and throttled mobile catalogue recovery. The marked browser fixture returned to zero stock and its archived state. The production Web build compiled with test placeholders for both providers, and the paused in-app Cron installer passed local PostgreSQL checks with Cron stubs. Hosted Cron, provider credentials, HTTPS hosting and device checks remain open. [Hosted acceptance report](HOSTED_ACCEPTANCE.md)
