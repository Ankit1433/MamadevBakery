# Bakery verification

Run local checks from the project root after fetching dependencies.

```sh
flutter analyze
flutter test
REQUIRE_CONNECTED_BACKEND=false dart deploy/build_web.dart
scripts/qa/web-budget.sh
```

The Flutter tests cover connected/demo runtime configuration, public-key validation, paise amounts, status rules, demo sign-in and role checks, persistent inventory and order records, expiry-aware inventory movements, retry handling, concurrent checkout, catalogue search at 390 px and 1440 px, an end-to-end mobile pickup order, and staff fulfillment and cash collection. The web size check enforces a 1 MiB gzip limit on the initial Dart bundle, a 300 KiB limit per bakery image, and a 1.5 MiB limit for bakery photography. Deferred Dart part sizes are reported separately. Browser transfer depends on the renderer and fonts as well as the app bundle.

## Browser integration

Use a matching version of Chrome and ChromeDriver. In one terminal run `chromedriver --port=4444`. In a second terminal run the demo order through the web app.

```sh
flutter drive -d web-server --headless --no-web-resources-cdn \
  --driver=integration_test/driver.dart \
  --target=integration_test/storefront_flow_test.dart
```

Pass `--chrome-binary=/path/to/chrome` when ChromeDriver needs an explicit browser path. The browser suite exercises four demo workflows using the same helpers as the widget suite.

- Sign in, search the catalogue, add an item to the cart, and confirm and track a cash pickup.
- Sign in during delivery checkout, save a Surat address, and confirm cash on delivery with the configured fee.
- Open the staff dashboard, complete each fulfillment transition for a pickup, and record the cash payment.
- Switch the customer profile among Gujarati, Hindi and English, then return to the catalogue and verify its search control.

Capture optional Chromium screenshots using the same demo-only tests. Keep this driver separate from hosted acceptance and use an empty destination directory for each run. It records the pickup, staff settlement and language screens, and captures corresponding failures when Chromium can still render the page.

```sh
BAKERY_QA_SCREENSHOT_DIR=/path/to/local/demo-evidence \
flutter drive -d web-server --headless --no-web-resources-cdn \
  --dart-define=BAKERY_QA_CAPTURE_DEMO=true \
  --driver=integration_test/demo_screenshot_driver.dart \
  --target=integration_test/storefront_flow_test.dart
```

## PostgreSQL regression

For a fresh PostgreSQL 17 container, run the migration and seed checks with the Supabase database component stubs.

```sh
scripts/qa/db-docker.sh --verify-restore
```

Add `--verify-api` to run the same database through a real PostgREST container. This option needs Docker and Python 3. The test binds the API to loopback and mints short-lived fixture tokens.

```sh
scripts/qa/db-docker.sh --verify-api --verify-restore --verify-upgrade
```

The REST check verifies explicit grants without automatic table access, guest catalogue reads, private product costs, owner-only profile and address access, address upsert, server-priced delivery, idempotent placement, and isolated staff actions. It also checks that the buyer sees a staff cancellation and the product's stock is restored.

The upgrade check compares the exact 21-, 30- and 39-migration manifests to the repository, then rehearses each path in an independent populated database. The 21-version case verifies historical accounts, stock, orders, payments and legacy checkout retries. The 30-version case adds an offline sale, its credit note and an Udhar balance. The 39-version case adds a converted counter sale, an invoice, an Udhar repayment, released store credit, a partial return and daily goals. The runner verifies these records and prior client calls after applying the remaining migrations without reseeding. Fresh-install regressions use a separate database.

Pass a release archive directory to test its standalone SQL. The v1.4 archive can supply just the 39-baseline artifact. The runner checks any supplied artifact against all baseline fixtures and rejects wrong histories and replays. Baselines without an artifact apply the pending migrations directly.

```sh
scripts/qa/db-docker.sh --verify-upgrade-sql /path/to/release
```

For a disposable, already migrated and seeded local Supabase database, run with an administrative database connection. The script inserts isolated fixture accounts and inventory, then removes them on exit.

```sh
PGHOST=127.0.0.1 PGPORT=54322 PGUSER=postgres PGDATABASE=postgres \
  scripts/qa/db-regression.sh
```

The SQL assertions exercise real PostgreSQL role and RLS policies, profile creation, private supplier costs, delivery minimums and locality matching, server pricing, order retries, customer order isolation, and cancellation stock restoration. The concurrency check confirms one database session is blocked by the other before allowing the pickup transaction to commit, then verifies the connected counter sale fails and only one unit is deducted. When the offline counter RPC is installed, the harness repeats the race with a queued offline sale attempting synchronization against that same last stock unit.

Payment database checks exercise the disabled feature flag, server-only capture permission, exact paise amounts, and idempotent event receipt. They use a test fixture and leave the payment feature disabled.

The PostgreSQL container covers migrations, role enforcement, and inventory behavior. Fixture tokens in the optional REST check exercise the API and database layers. A local Supabase stack can additionally exercise GoTrue, Storage, and Realtime service wiring. Verify those services again with the hosted project's settings.


## Continuous checks

The GitHub workflow runs the Flutter analyzer and test suite, a demo Web release and container check, the Chromium checkout flow, PostgreSQL migration and restore checks, and Edge Function tests with fixtures. It uses neither production credentials nor a deployed project. [Workflow](../.github/workflows/checks.yml)

Run the runtime check against a built Web artifact with Docker running.

```sh
docker buildx build --load --target prebuilt -t bakery-web:qa .
scripts/qa/web-docker-smoke.sh bakery-web:qa
deno test --no-prompt supabase/functions
```

SQL fixtures under `supabase/tests/*.sql` run in filename order. Each fixture should roll back its own changes to keep the suite independent. The checkout race uses separate database sessions to observe actual stock locking. With retail migrations installed, separate cashier sessions also try to return the same items, spend the same credit, and check out across a unit conversion change. The suite checks persisted credit, cash and stock totals, shopper isolation, and retries from a new database session. The optional restore drill repeats the suite after recovering a saved checkout. With upgrade verification enabled, it also uses the staging archive verifier on a populated local archive and rejects a tampered history and a mismatched project. [Recovery guide](RECOVERY.md)

Live Razorpay payment and refund, FCM delivery, OCI hosting, and mobile distribution require their respective staging credentials, devices or infrastructure. The local checks exercise their business behavior with controlled data. [Deployment](DEPLOYMENT.md)

## Staging acceptance evidence

Use individual staging customer and staff accounts. Record the app revision, project, device or browser, and test order references. Check each workflow with disposable data and leave live payment modes disabled.

| Workflow | Evidence to capture |
| --- | --- |
| Registration and address book | Sign up, follow the approved confirmation redirect, sign in, and create and edit a saved address. Verify that another customer cannot see it. |
| Cash pickup and delivery | Submit both orders, check the server totals and fees, follow each fulfillment step, and verify the order appears on the correct customer account. Cancel one order and confirm that stock is restored. |
| Counter and reporting | Scan a barcode on supported hardware, bill and download a receipt, close the till, and compare the sales, gross profit and delivery totals with the orders. |
| Promotions and scheduling | Check active coupon limits, component stock, earned loyalty and referral reversals, approved recurring orders, special-order intake, and the last available society slot. |
| Languages and accessibility | Switch between English, Gujarati and Hindi. Navigate the storefront with keyboard and screen reader and test on a small Android phone and desktop. |
| Providers and recovery | Capture test-mode payment, refund and notification results, then verify a restore into a disposable target with outbound jobs paused. |
