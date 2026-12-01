# Bakery verification

Run local checks from the project root after fetching dependencies.

```sh
flutter analyze
flutter test
flutter build web --no-web-resources-cdn
scripts/qa/web-budget.sh
```

The Flutter tests cover paise amounts, status rules, demo sign-in and role checks, persistent inventory and order records, expiry-aware inventory movements, retry handling, concurrent checkout, catalogue search at 390 px and 1440 px, an end-to-end mobile pickup order, and staff fulfillment and cash collection. The web size check enforces a 1 MiB gzip limit on the Dart bundle, a 300 KiB limit per bakery image, and a 1.5 MiB limit for bakery photography. Browser transfer depends on the renderer and fonts as well as the app bundle.

## Browser integration

Use a matching version of Chrome and ChromeDriver. In one terminal run `chromedriver --port=4444`. In a second terminal run the demo order through the web app.

```sh
flutter drive -d web-server --headless --no-web-resources-cdn \
  --driver=integration_test/driver.dart \
  --target=integration_test/storefront_flow_test.dart
```

Pass `--chrome-binary=/path/to/chrome` when ChromeDriver needs an explicit browser path. The browser test signs in, finds a product, adds it to the cart, confirms a pickup order, and checks the receipt and tracking screen.

## PostgreSQL regression

For a fresh PostgreSQL 17 container, run the migration and seed checks with the Supabase database component stubs.

```sh
scripts/qa/db-docker.sh
```

For a disposable, already migrated and seeded local Supabase database, run with an administrative database connection. The script inserts isolated fixture accounts and inventory, then removes them on exit.

```sh
PGHOST=127.0.0.1 PGPORT=54322 PGUSER=postgres PGDATABASE=postgres \
  scripts/qa/db-regression.sh
```

The SQL assertions exercise real PostgreSQL role and RLS policies, profile creation, private supplier costs, delivery minimums and locality matching, server pricing, order retries, customer order isolation, and cancellation stock restoration. The concurrency check confirms one database session is blocked by the other before allowing the pickup transaction to commit, then verifies the counter sale fails and only one unit is deducted.

Payment database checks exercise the disabled feature flag, server-only capture permission, exact paise amounts, and idempotent event receipt. They use a test fixture and leave the payment feature disabled.

The PostgreSQL container covers migrations, role enforcement, and inventory behavior. A local Supabase stack exercises GoTrue, PostgREST, Storage, and Realtime service wiring. Hosted deployment needs a separate smoke test against its own configuration.
