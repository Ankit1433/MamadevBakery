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

## Build and deploy

```sh
flutter analyze
flutter test
flutter build web --no-web-resources-cdn
scripts/qa/web-budget.sh
flutter build appbundle
```

Pass the same public `--dart-define` values from your run command to the build commands for a connected deployment. Serve `build/web` over HTTPS from static hosting. Web routes use URL fragments so direct links work with ordinary static hosting. To publish under a subpath, pass a matching `--base-href` with a trailing slash. Locally, serve a built demo with `python3 -m http.server 3000 --directory build/web`.

For Android distribution, set the intended app ID and configure release signing in the Android project before uploading an app bundle. For iOS, use macOS with Xcode, set the bundle ID and signing team, then run `flutter build ipa` with the public client settings. Configure the confirmation email redirect to your deployed web URL in Supabase Auth. Customers can then return to the mobile app and sign in after confirming.

For the hosted backend, run `supabase link --project-ref YOUR_PROJECT_REF` and `supabase db push`. Set up the real product catalogue, delivery zones and admin accounts before customer use. Local migrations and seed are included. Sample catalogue photography and delivery areas are illustrative.

## Delivery, stock and payments

Admin zone rules set covered neighbourhood phrases, minimum order values and delivery fees. Checkout validates locality eligibility and the order minimum on the server. Staff verify the destination before dispatch and assign a rider or record an external booking reference. The normal delivery time is a customer preference. Society scheduling requires configured slots.

Supabase calculates prices and deducts unexpired batches in one transaction. Counter billing uses the same stock transaction. A cancelled order restores its allocations. A staff member records cash collection independently of fulfillment, and records a manual refund after returning funds. In the local demo, one running app instance serializes changes to its own data.

Cash checkout and manual dispatch are ready for the MVP. The schema provides foundations for coupons, combo components, loyalty, recurring orders, bulk orders and notifications. Coupons remain off by default and require both the database flag and the Flutter build flag. The signed Razorpay capture receiver is disabled by default. Online payment still needs gateway order creation, checkout UI and gateway testing. FCM, automated courier booking, barcode scanning and advanced reporting remain future work.

## Project and checks

- [Contributor guide](AGENTS.md) describes shared contracts and workstream ownership.
- [Implementation tracker](docs/PROGRESS.md) records integration and verification.
- [QA guide](docs/QA.md) has browser, database and performance commands.
