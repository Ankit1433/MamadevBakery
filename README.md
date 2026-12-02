# Smart Bakery

Smart Bakery is a Flutter storefront and staff console for a family bakery at Udhna Teen Rasta in Surat. Customers can browse the catalogue, order for store pickup or local delivery, pay in cash, and track their order. Staff use the same inventory for customer orders and counter sales.

## Run the local demo

Install stable Flutter 3.41.6 or later and Chrome, then use the repository root.

```sh
flutter doctor
flutter pub get
flutter run -d chrome --web-port=3000
```

Demo mode starts when both Supabase settings are empty. The app uses sample products, delivery areas and built-in test roles. Demo selections, address records, stock and orders persist in the current browser or installation. Clear site or app data to reset them.

- In **Profile**, choose **Use demo customer**. Add items, choose pickup or local delivery, and place a cash order.
- For a delivery test, place at least ₹199 of items, choose Zone A, and use a street address containing **Udhna Teen Rasta** or **Udhna Gam**. A sample address is **12 Main Road, Udhna Gam, Surat** with test phone **9000000001**.
- Sign out in **Profile**, then choose **Use demo admin** to process the order, edit the catalogue, adjust inventory or record a counter sale. The console is also available at `/#/admin` on web. Use the console's language control to switch to Gujarati.

## Run with Supabase

Install Docker and the Supabase CLI. Start the local services and check the displayed API URL, public client key and mail inbox URL.

```sh
supabase start
supabase status
cp .env.example .env
```

Set `SUPABASE_URL` to the local API URL, usually `http://127.0.0.1:54321`. Set `SUPABASE_PUBLISHABLE_KEY` to the local publishable or legacy anon key. For a physical device, configure a reachable Supabase URL. For live traffic use HTTPS and the hosted project’s public client key.

```sh
. ./.env
flutter run -d chrome --web-port=3000 \
  --dart-define="SUPABASE_URL=$SUPABASE_URL" \
  --dart-define="SUPABASE_PUBLISHABLE_KEY=$SUPABASE_PUBLISHABLE_KEY" \
  --dart-define="BAKERY_NAME=$BAKERY_NAME" \
  --dart-define="BAKERY_WHATSAPP=$BAKERY_WHATSAPP" \
  --dart-define="ENABLE_COUPONS=$ENABLE_COUPONS"
```

Register a test account in the app, open the confirmation email in the local mail inbox, and sign in. Grant staff access to a confirmed account through the database, then sign that user in again. The app reads roles from Supabase, and the database applies role checks on admin operations. See the role grant and deployment instructions in [Backend setup](supabase/README.md).

`BAKERY_NAME` sets the in-app brand. `BAKERY_WHATSAPP` takes an international phone number containing only digits, including the country code. Client build values are public. Service-role keys and payment secrets belong in server-side configuration.

## Phase 2 features

- Customers can choose English, Gujarati or Hindi, install the storefront as a PWA, and opt in to order push notifications after the provider is configured. The account and order pages link to the shop’s configured WhatsApp number.
- Cash pickup, local delivery and counter billing are available. Connected stores can configure coupons, component-based combos, society slots, free delivery, loyalty and referrals. Customers can submit weekly cash plans and enquiries for bulk, office or celebration orders. Staff approve and review those requests.
- The staff console supports barcode lookup and optional mobile camera scanning, receipt PDFs, suppliers and purchases, inactive product CSV import, cash closing, delivery contribution and public storefront settings.
- Razorpay adds online checkout, payment reservations, retries and reconciliation, with refund requests for eligible orders. Online payments and push ship behind flags. Outbound services need staging credentials and an acceptance pass before activation.

## Build and verify

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
scripts/qa/db-docker.sh --verify-restore
REQUIRE_CONNECTED_BACKEND=false dart deploy/build_web.dart
scripts/qa/web-budget.sh
```

The commands above build a demo Web release. For a connected Web build, export the public settings from `.env` and set `REQUIRE_CONNECTED_BACKEND=true`. The build helper validates the client credentials and writes provider configuration files only for enabled features. Android and iOS release builds use their own signing credentials. Follow the platform and container setup instructions for distribution. [Deployment guide](docs/DEPLOYMENT.md)

## Delivery, stock and payments

Supabase applies the locality, basket minimum, promotion, available stock and capacity rules at checkout. Orders and counter sales share inventory transactions. Online reservations hold stock until payment settles or the reconciliation job releases it. Paid orders and refunds use provider-verified amounts.

Stock receiving records invoice costs. Sales margin uses the product cost stored on each order line. Delivery contribution uses the recorded rider or courier expense, and cash close uses the collection and refund timestamps for the Surat business day.

Local demo mode retains the sample catalogue, cash checkout and counter workflows. Connected workflows require a migrated Supabase project. [Backend setup](supabase/README.md)

## Project and checks

- [Contributor guide](AGENTS.md) describes shared contracts and workstream ownership.
- [Implementation tracker](docs/PROGRESS.md) records integration and verification.
- [QA guide](docs/QA.md) has browser, database and performance commands.
- [Shop operations](docs/OPERATIONS.md) covers daily work.
- [Production launch checklist](docs/LAUNCH_CHECKLIST.md) lists approvals, credentials and release checks.
