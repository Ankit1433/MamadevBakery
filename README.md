# Mamadev Bakery (Smart Bakery)

Mamadev Bakery is a Flutter storefront and staff dashboard for a family bakery at Udhna Teen Rasta in Surat. Customers browse the catalogue, place cash orders for pickup or local delivery, and track their orders. Staff manage the catalogue, fulfil orders, and record counter sales from the same inventory.

| Area | What it does |
| --- | --- |
| Storefront | Product search, persistent cart, saved addresses, order tracking, and English, Gujarati, and Hindi. The web storefront can be installed as a PWA. |
| Staff dashboard | Order fulfilment, stock batches and expiry, delivery zones, counter billing with PDF receipts, supplier purchases, and daily cash closing. |
| Backend | Supabase Auth and PostgreSQL enforce staff access, checkout pricing, delivery rules, and stock allocation across customer and counter orders. |
| Optional integrations | Razorpay checkout and Firebase Cloud Messaging are disabled by default and require provider configuration. |

**Stack** · Flutter, Dart, Riverpod, GoRouter, Supabase, PostgreSQL, and Supabase Edge Functions.

**Project status** · The operator reported 49 migrations on staging. Authenticated staging checkout, staff roles, inventory, counter billing and growth tests passed. The acceptance report records the provider, browser and device checks that remain before launch. [Implementation tracker](docs/PROGRESS.md) · [Hosted acceptance](docs/HOSTED_ACCEPTANCE.md)

The staging downloads include signed Android builds, a connected Web ZIP, the incremental SQL file from 39 migrations, and SHA-256 checksums. [1.4.0 staging artifacts](https://github.com/Ankit1433/MamadevBakery/tree/release-1.4.0-assets)


## Storefront screenshots

| Home | Categories | Product grid |
| --- | --- | --- |
| <img src="docs/screenshots/home.jpg" alt="Bakery home screen with pickup and local delivery options" width="210"> | <img src="docs/screenshots/categories.jpg" alt="Catalogue search and product category filters" width="210"> | <img src="docs/screenshots/products.jpg" alt="Product grid with photos, prices, and Add buttons" width="210"> |

## Run the local demo

Install stable Flutter 3.41.6 or later and Chrome. Clone the repository and run the demo.

```sh
git clone https://github.com/Ankit1433/MamadevBakery.git
cd MamadevBakery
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

## Connected features and integrations

- Customers can choose English, Gujarati or Hindi, install the storefront as a PWA, and opt in to order push notifications after the provider is configured. The account and order pages link to the shop’s configured WhatsApp number.
- Cash pickup, local delivery and counter billing are available. Connected stores can configure coupons, component-based combos, society slots, free delivery, loyalty and referrals. Customers can submit weekly cash plans and enquiries for bulk, office or celebration orders. Staff approve and review those requests.
- The staff console supports barcode lookup and optional mobile camera scanning, receipt PDFs, suppliers and purchases, inactive product CSV import, cash closing, delivery contribution and public storefront settings.
- Razorpay adds online checkout, payment reservations, retries and reconciliation, with refund requests for eligible orders. Online payments and push ship behind flags. Outbound services need staging credentials and an acceptance pass before activation.

## Current release

- Under the advanced counter flag, staff can hold sales, save provisional offline drafts, resolve stock conflicts online, issue full credit notes, and generate thermal receipts and barcode labels.
- Connected staff can receive purchases in parts, manage supplier and Udhar ledgers, record expenses and physical stock counts, preview catalogue import, and open reports that label demand estimates.
- Eligible cash orders can redeem loyalty points after the shop enables the feature. Staff can manage opt-in membership, feedback and coupon-backed campaigns. Customers can choose a light, dark or system appearance.
- Customers can request Web password recovery, review privacy settings, remove eligible accounts, and see in-stock suggestions based on their own completed paid purchases.
- Staff can create supplier purchase orders, receive their matching invoice, record exact-batch stock disposal, export inventory, and view net product revenue and gross margin.
- The connected dispatch board groups society orders by slot, records rider assignment, and records how delivery was handed off.
- Connected growth settings cover dated birthday cake and festival hamper enquiries, birthday reminder consent, and controls for promotional offers. [Admin user guide](docs/OPERATIONS.md)

## Build and verify

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
scripts/qa/db-docker.sh --verify-api --verify-restore --verify-upgrade
REQUIRE_CONNECTED_BACKEND=false dart deploy/build_web.dart
scripts/qa/web-budget.sh
```

The commands above build a demo Web release. For a connected Web build, export the public settings from `.env` and set `REQUIRE_CONNECTED_BACKEND=true`. The build helper validates the client credentials and writes provider configuration files only for enabled features. Android and iOS release builds use their own signing credentials. Follow the platform and container setup instructions for distribution. [Deployment guide](docs/DEPLOYMENT.md)

## Delivery, stock and payments

Supabase applies the locality, basket minimum, promotion, available stock and capacity rules at checkout. Orders and counter sales share inventory transactions. Online reservations hold stock until payment settles or the reconciliation job releases it. Paid orders and refunds use provider-verified amounts.

Stock receiving records invoice costs. Sales margin uses the product cost stored on each order line. Delivery contribution uses the recorded rider or courier expense, and cash close uses the collection and refund timestamps for the Surat business day.

Local demo mode retains the sample catalogue, cash checkout and counter workflows. Connected workflows require a migrated Supabase project. [Backend setup](supabase/README.md)

## Project documentation

- [Contributor guide](AGENTS.md) describes shared contracts and workstream ownership.
- [Implementation tracker](docs/PROGRESS.md) records integration and verification.
- [QA guide](docs/QA.md) has browser, database and performance commands.
- [Acceptance and test report](docs/ACCEPTANCE.md) records feature coverage and staging limitations.
- [Staging operator runbook](docs/STAGING_RUNBOOK.md) covers the existing hosted project, backup, deployment and cash acceptance.
- [Shop operations](docs/OPERATIONS.md) covers daily work.
- [Production launch checklist](docs/LAUNCH_CHECKLIST.md) lists approvals, credentials and release checks.
- [Security audit](docs/SECURITY.md) records authorization, storage and release checks.
- [Recovery guide](docs/RECOVERY.md) covers restore verification and rollout recovery.

- [Staff quick guide in English, Gujarati, and Hindi](docs/STAFF_QUICK_GUIDE.md)
- [Staff permission matrix](docs/PERMISSIONS.md)
