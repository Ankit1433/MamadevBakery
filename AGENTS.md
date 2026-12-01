# Smart Bakery contributor guide

The Flutter app lives at the repository root. Use feature-first UI under `lib/features`, Riverpod for shared state and dependency injection, GoRouter for navigation, and repository interfaces in `lib/core`. Both demo and Supabase use the same interfaces. Monetary amounts are integer paise. The Supabase database owns pricing, eligibility, inventory, and role checks.

- Lead owns all shared files, including `lib/core`, `lib/data`, navigation, platform scaffolding, dependencies, assets, setup docs, and integration.
- Customer agent owns `lib/features/customer`.
- Backend agent owns `supabase` except `supabase/tests`.
- Admin agent owns `lib/features/admin`.
- QA agent owns `test`, `integration_test`, `supabase/tests`, `scripts/qa`, and `docs/QA.md`.

Use the assigned worktree and avoid changes outside your ownership. Ask the lead to coordinate shared interfaces or dependencies. Format Dart and keep zero analysis findings. Report only checks actually run. See `docs/PROGRESS.md`.
