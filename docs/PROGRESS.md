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

## Phase 2 and Phase 3

Counter billing and Gujarati staff controls are available. Coupons and capacity-limited society scheduling have database support behind disabled flags. Sample combos are stocked catalogue items. The signed Razorpay capture receiver has local verification. Gateway order creation, customer online checkout and production settlement still need implementation and validation.

Future work includes bundle-component inventory, loyalty and referral experiences, opt-in notifications and reminders, recurring-order and bulk-order management, barcode scanning, automated courier integrations, and advanced sales and delivery reporting.
