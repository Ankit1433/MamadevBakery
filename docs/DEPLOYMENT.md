# Deployment

Use a separate Supabase project for staging and retain cash checkout while testing external integrations. Confirm the bakery name, WhatsApp number, service areas, stock and staff accounts before giving customers the live URL. [Backend setup](../supabase/README.md)

## Public build configuration

Use Flutter 3.41.6 or newer with the committed lockfile. Start with the example public settings.

```sh
cp .env.example .env
```

Set `SUPABASE_URL` to the HTTPS API origin and `SUPABASE_PUBLISHABLE_KEY` to the publishable or legacy anon key of the same project. Set `REQUIRE_CONNECTED_BACKEND=true` for a connected release. `BAKERY_NAME` sets the display name and `BAKERY_WHATSAPP` takes digits including the country code. The build settings are visible in the delivered app.

The template leaves `ENABLE_RAZORPAY`, `ENABLE_PUSH_NOTIFICATIONS` and `ENABLE_CAMERA_SCANNER` off. Turn on a client feature when its server settings and matching platform credentials are ready. Store Postgres passwords, service-role keys, payment secrets and the Firebase service-account document in their own server-side secret stores.

```sh
set -a
. ./.env
set +a
flutter pub get --enforce-lockfile
dart deploy/build_web.dart
scripts/qa/web-budget.sh
```

The web build script validates the backend pair and rejects a secret/service-role key before writing the release. For a demo build, leave the backend pair empty and set `REQUIRE_CONNECTED_BACKEND=false`.

## Roll out to the existing Supabase staging project

Keep the existing staging project reference and take a recoverable backup. The last operator report confirmed the 39-migration v1.3.0 baseline. Check the target project and pending versions before applying the incremental migrations. Apply from the reviewed `work` revision and omit `--include-seed` so existing products, stock and orders are preserved.

```sh
supabase login
supabase link --project-ref "$SUPABASE_PROJECT_REF"
supabase migration list --linked
supabase db push --linked --dry-run
supabase db push --linked
supabase functions deploy razorpay-checkout --use-api
supabase functions deploy razorpay-webhook --use-api
supabase functions deploy bakery-notifications --use-api
deploy/staging_smoke.sh
```

Export `SUPABASE_PROJECT_REF` and the staging `SUPABASE_PUBLISHABLE_KEY` for the smoke script. It reads storefront settings, checks that anonymous catalogue responses omit supplier cost, and confirms anonymous access to orders is denied. Use test customer and staff accounts to verify sign-in, placing and updating cash orders, and inventory changes after the rollout. Leave Razorpay and push flags off until the related provider checks pass.

For Mamadev Bakery’s existing staging project, use the consolidated local rollout. It verifies a restored backup before applying, confirms the deployment and keeps credentials on the operator machine or in Supabase. [Staging operator runbook](STAGING_RUNBOOK.md)

The v1.4.0 SQL Editor artifact is `MamadevBakery-Staging-Upgrade-1.4.0-from-39.sql`. Verify the target, capture and restore-check a backup, and run the entire file during an approved window. The exact baseline guard, one transaction, and recorded CLI history preserve existing rows and reject replay. Verify the final count is 49. The 1.3.0 release artifacts retain the earlier 21- and 30-migration paths.

```sh
deploy/build_incremental_sql.sh 4963db142bf6f93105677b1f274ae83c2a33491f HEAD > MamadevBakery-Staging-Upgrade-1.4.0-from-39.sql
```

### Auth and staff setup

In Supabase **Authentication → URL Configuration**, set the Site URL to the exact HTTPS staging storefront origin and allow the URLs used for confirmation and recovery. The Flutter Web recovery link uses the storefront origin and path followed by `/#/profile?reset-password=true`. Open the link in the browser profile that requested it so the PKCE verifier is available. Android and iOS customers can recover access through the Web storefront. Keep localhost in the separate local project. Use a domain and SMTP sender you control before inviting real customers. Test sign-up, confirmation, recovery and subsequent sign-in against the intended hosted configuration. For a private cash-checkout test before SMTP is configured, create a disposable confirmed account in **Authentication → Users**.

For staff access, first confirm the staff identity in Auth, then grant its role from the database administration console using the exact confirmed email or user ID. Verify the account can open the staff console and that an ordinary customer is denied from a separate session. [Staff role setup](../supabase/README.md#local-supabase)

### Rollback-only hosted financial acceptance

Run [staging_financial_acceptance.sql](../deploy/staging_financial_acceptance.sql) in the verified staging SQL Editor as the database operator. The file checks a positive store-credit payment, supplier payment and reversal, expense reversal, the cash close on an unused historical date, and generation of one approved recurring plan. It creates synthetic records in one PostgreSQL subtransaction and rolls them back before reporting success. The operator should see a single result row confirming the rollback. Sequence numbers may advance. The test exits if it detects external integration flags or activity on its historical test date.

The SQL checks exercise hosted PostgreSQL functions. Browser, device, and scheduled Cron execution have separate acceptance cases. [Hosted acceptance report](HOSTED_ACCEPTANCE.md)

## Docker Web

The Flutter artifact is architecture-independent. The prebuilt target packages that artifact with unprivileged Nginx. Build this target on an existing Oracle Ampere ARM64 or AMD64 VM, or use Buildx on a development machine to build the desired runtime architecture.

```sh
docker buildx build --load --target prebuilt -t bakery-web:local .
scripts/qa/web-docker-smoke.sh bakery-web:local
docker run -d --name bakery-web --restart unless-stopped \
  --read-only --tmpfs /tmp:size=32m,mode=1777 --cap-drop=ALL \
  --security-opt=no-new-privileges \
  -p 127.0.0.1:3000:8080 bakery-web:local
curl --fail http://127.0.0.1:3000/healthz
```

The full `web` target compiles Flutter in an AMD64 builder. It accepts the public values in the Dockerfile as build arguments. Its default requires a connected backend. Use the prebuilt target on an ARM64 VM to keep the SDK out of that host's build.

```sh
docker buildx build --load --target web -t bakery-web:connected \
  --build-arg SUPABASE_URL \
  --build-arg SUPABASE_PUBLISHABLE_KEY \
  --build-arg BAKERY_NAME \
  --build-arg BAKERY_WHATSAPP .
```

For a full Docker demo image, keep the backend arguments empty and pass `--build-arg REQUIRE_CONNECTED_BACKEND=false`. Image tags should identify the app revision and target environment. Keep the preceding healthy image or artifact when releasing.

## Oracle Cloud VM and HTTPS

Use an existing OCI Linux instance with Docker and a public DNS name. On Ampere, transfer the versioned `build/web` directory and the Docker files or build a `linux/arm64` prebuilt image. The application container listens on port 8080 and the example exposes it on the host loopback at port 3000.

Configure the host firewall and OCI security group for HTTPS and the certificate challenge. Restrict SSH to trusted administration sources. Point DNS to the VM and configure an HTTPS reverse proxy to the loopback port. A Caddy configuration for the example mapping is below.

```caddyfile
bakery.example.com {
    reverse_proxy 127.0.0.1:3000
}
```

Set Supabase Auth's Site URL and explicit email redirect URLs to the serving HTTPS origin. Test confirmation and password recovery on a staging account. The Flutter admin route is `/#/admin`. Service-worker and bootstrap responses revalidate on each visit so updates and notification opt-in use the current assets.

The shipped headers constrain framing, plugin objects and the page base. If adding a full script and connection policy, stage it in report-only mode using the exact Supabase HTTP and WebSocket origins, `checkout.razorpay.com` and the payment origins observed in gateway test mode, and the Firebase SDK and messaging origins used after opt-in. Exercise each flow before enforcing the extended policy. [Security review](SECURITY.md)

## Razorpay

Use a Razorpay test account, a staging Supabase project, and an HTTPS storefront. Apply migrations, deploy the checkout and webhook Edge Functions, then configure the gateway webhook and corresponding test secrets.

```sh
supabase link --project-ref YOUR_STAGING_PROJECT_REF
supabase db push
supabase functions deploy razorpay-checkout
supabase functions deploy razorpay-webhook
supabase secrets set --env-file /path/outside/the/repository/payment-secrets.env
```

| Edge variable | Value |
| --- | --- |
| `RAZORPAY_MODE` | `test` for the staging project and `live` for the reviewed live project |
| `RAZORPAY_KEY_ID` and `RAZORPAY_KEY_SECRET` | API key pair for that mode |
| `RAZORPAY_WEBHOOK_SECRET` | The signing secret shared with the Razorpay webhook |
| `RAZORPAY_CHECKOUT_URL` | The public storefront URL ending in `/razorpay-checkout.html` |
| `RAZORPAY_STOREFRONT_URL` | The main storefront URL on the same HTTPS origin |
| `RAZORPAY_CALLBACK_URL` | The Supabase Edge URL ending in `/functions/v1/razorpay-checkout` |
| `RAZORPAY_RECONCILE_SECRET` | A private secret used only by the payment reconciliation scheduler |

Create the provider webhook at `https://YOUR_PROJECT.supabase.co/functions/v1/razorpay-webhook` and select captured-payment and processed-refund events. The payment and callback endpoints use their own verification, as declared in `supabase/config.toml`. The build helper writes the browser's public `razorpay-public-config.json` when Razorpay is enabled. For manual builds, copy [the example](../web/razorpay-public-config.example.json), change `api_url` to the checkout Edge URL and include the resulting file under the checkout page's origin.

Schedule a POST to the checkout Edge URL with JSON body `{"action":"reconcile"}` and header `x-bakery-reconcile-secret` using a trusted job with a private secret store. Run it regularly so unpaid reservations are released and provider inconsistencies can be reconciled. Verify creation, capture, duplicate receipt, cancellation, expiry and refunds with test credentials before enabling the database and client features for live traffic.

## Firebase Cloud Messaging

Register the platforms used by the bakery in a Firebase project. Add the matching public values from [.env.example](../.env.example), including the public VAPID key for Web. On iOS set the Push Notifications capability and install a valid APNs key in Firebase. On Android, match the registered app identity to the final Gradle application ID. The browser needs HTTPS and a service worker served from the storefront origin. The Web build helper writes `bakery-firebase-config.js` when push is enabled. For a manual Flutter build, fill the public values in `web/bakery-firebase-config.example.js` and save it as `bakery-firebase-config.js` beside the deployed worker.

Set the private `BAKERY_NOTIFICATION_WORKER_SECRET` and `BAKERY_FCM_SERVICE_ACCOUNT` in the notification Edge Function environment. `BAKERY_NOTIFICATION_APP_URL` optionally supplies the storefront URL for notification links. Store the service-account JSON as one environment value. Deploy and schedule the worker using the backend's documented endpoint and header. Verify permission handling, opt-in, unsubscribe, device-token cleanup and actual delivery in staging before enabling live push.

## Weekly order scheduling

Enable the store setting for recurring orders after testing customer consent, staff approval, and cash fulfillment. The worker runs due plans in small batches in Surat time. In a project with Supabase Cron configured, schedule this command under a database owner. A trusted service-role worker can call the same RPC.

```sql
select cron.schedule(
  'bakery-weekly-due',
  '*/15 * * * *',
  $$select public.generate_due_growth_recurring(20);$$
);
```

When restoring a database or pausing automated order creation, leave the job stopped until the restored plans and customer choices have been reviewed.

For opted-in birthday reminders, enable the birthday reminder setting after testing consent and add a separate database-owner job. This queues reminders for birthdays seven days away using the Surat date and deduplicates each customer's event for the year.

```sql
select cron.schedule(
  'bakery-birthday-reminders',
  '20 * * * *',
  $$select public.queue_growth_birthday_reminders(100);$$
);
```

## Android

Install Android Studio's supported platform and command-line tools and Java 17. Run `flutter doctor` and review SDK licenses. Set the store's permanent application ID before signing. For a personal demo device use a debug APK.

```sh
flutter build apk --debug
```

Create or retrieve the Google Play upload keystore, copy `android/key.properties.example` to `android/key.properties`, and fill the four signing fields on a private machine. Keep a separate protected copy of the keystore and its recovery information. Set `ORG_GRADLE_PROJECT_bakeryApplicationId` to the permanent ID. A release built without key properties is unsigned.

```sh
export ORG_GRADLE_PROJECT_bakeryApplicationId=in.example.bakery
flutter build apk --release --split-per-abi --dart-define-from-file=/path/private/public-client.json
flutter build appbundle --release --dart-define-from-file=/path/private/public-client.json
```

The JSON contains the public keys from the build settings and boolean values as strings. Upload `build/app/outputs/bundle/release/app-release.aab` to the internal Play testing track first. Use the Android SDK's `apksigner verify --print-certs` for an APK and `jarsigner -verify -verbose -certs` for the signed AAB. Verify launch, login, payments returning to orders, barcode permissions and opt-in push on the intended devices.

### GitHub APK updates for Android staging

Build the connected ARM64 staging APK with `--dart-define=ENABLE_GITHUB_ANDROID_UPDATES=true` and keep this flag off for Play builds. The app checks the feed once when the storefront opens in a new app session. A newer build offers **Download update** or **Later**. The download opens in the browser, and Android handles installation and preserves app data when the package ID and signing certificate match. An app version released before the update check needs one manual APK update.

To publish the next staging update, increase the Flutter build number, sign with the existing staging key, and publish `Mamadev-Bakery-<version>-staging-arm64.apk` to GitHub. Download it back, verify the signing certificate, manifest version and checksum, then update `update.json` at the root of the `android-updates` branch. Set `packageId` to `in.smartbakery.smart_bakery`, `versionName` to the APK's numeric `major.minor.patch`, `versionCode` to the APK build number as an integer, and `revision` to the full lowercase Git commit SHA that contains the APK. The app constructs the URL in this repository from the immutable artifact revision. Publish the feed last so it always refers to a verified download.

Use the manual **Staging build candidates** GitHub Actions workflow to exercise Android release packaging without signing materials. Those versioned APK and AAB candidates are unsigned. The normal **Bakery checks** workflow also uploads the tested demo Web build. Produce installable artifacts on the trusted signing machine, then verify against the preceding signed staging APK.

```sh
export BAKERY_BUNDLETOOL_JAR=/path/to/verified-bundletool.jar
deploy/verify_android_release.sh ./new.apk ./new.aab ./previous.apk 1.4.0 6
deploy/staging_release_notes.sh PREVIOUS_SOURCE_REVISION HEAD > RELEASE_NOTES.md
```

The verifier checks signing continuity, the application ID, increasing build numbers, bundle structure, supported ABIs and APK alignment. The published release includes checksums after verifying the exact files. Protect the signing key and configuration separately. If a release needs to be corrected after users install it, pause the update feed by pointing it to a previously verified build, then issue the corrected APK with a higher build number. Android app data and database state remain subject to their own release compatibility checks.

## iOS

Use macOS with Xcode and CocoaPods. The project targets iOS 15 or newer. Open `ios/Runner.xcworkspace`, choose the distribution team, set the registered bundle ID, and enable the signing capabilities used by the build. Increase the build number for each distribution upload.

```sh
flutter doctor
flutter pub get --enforce-lockfile
flutter build ipa --release --dart-define-from-file=/path/private/public-client.json
```

Use Xcode Organizer or Transporter to upload to App Store Connect. Use TestFlight for the same device checks as Android. Check confirmations and payment return behavior through the deployed HTTPS storefront. Apple account details, certificates, provisioning and App Store Connect uploads are operator actions.

## Changes and rollback

Run the [verification commands](QA.md) against staging and take a [recoverable backup](RECOVERY.md) before changing the data schema, integration flags, or live app. Validate `/healthz`, the customer and staff routes, at least one cash pickup, and price and stock changes before routing traffic to the new revision. Restore the preceding web artifact only when it remains compatible with the active database schema.

Record the source revision, client flags, applied migration versions and Edge Function revisions with each rollout. If a release is faulty, pause customer checkout in **Store settings** and pause the affected scheduler jobs if needed. Restore the preceding compatible app or Edge Function artifact. Prefer a corrective database migration for an additive rollout. Restore a backup only after assessing and reconciling any newer orders, payments and customer changes.

For monitoring, configure an HTTPS check against `/healthz` and run the read-only smoke script against staging after releases. Review Supabase Auth, PostgREST and Edge Function logs for matching time windows and request IDs. Track failed payment reconciliation, scheduler failures and pending notification retries. Keep addresses, phone numbers, payment details, tokens and provider signatures out of alerts and issue reports. Assign one staff contact to receive alerts and record who can pause and restore the service.
