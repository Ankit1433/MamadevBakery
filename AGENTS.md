# Smart Bakery contributor guide

The Flutter app lives at the repository root. Use feature-first UI under `lib/features`, Riverpod for shared state and dependency injection, GoRouter for navigation, and repository interfaces in `lib/core`. Both demo and Supabase use the same interfaces. Monetary amounts are integer paise. The Supabase database owns pricing, eligibility, inventory, and role checks.

- Lead owns all shared files, including `lib/core`, `lib/data`, navigation, platform scaffolding, dependencies, assets, setup docs, and integration.
- Customer agent owns `lib/features/customer`.
- Backend agent owns `supabase` except `supabase/tests`.
- Admin agent owns `lib/features/admin`.
- QA agent owns `test`, `integration_test`, `supabase/tests`, `scripts/qa`, and `docs/QA.md`.

Use the assigned worktree and avoid changes outside your ownership. Ask the lead to coordinate shared interfaces or dependencies. Format Dart and keep zero analysis findings. Report only checks actually run. See `docs/PROGRESS.md`.

## Phase 2 workstreams

- Payments owns the customer checkout screen, the payments feature and Razorpay functions. Use migration suffixes `007xx`.
- Growth owns the growth feature and checkout pricing/inventory extensions in migration suffixes `006xx`. Coordinate checkout changes with Payments.
- Shop Operations owns the staff feature and migration suffixes `008xx`.
- Customer owns the remaining customer screens, notifications, PWA install, and migration suffixes `009xx`.
- QA owns CI, deployment files, regression suites and security/operations verification. Feature teams may add their own SQL coverage.
- Lead owns the app router, SDK dependencies, platform targets, environment configuration, launch checklist and final integration.

Use the signed-in Supabase client through `connectedClientProvider` when implementing feature-specific service adapters. Its demo value is null. Resolve business rules on the server and explicitly gate optional features. Test payment and notification providers with disposable fixtures. Public deployment and live financial activity require the owner's approval.
