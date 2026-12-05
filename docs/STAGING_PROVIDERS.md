# Staging providers and scheduled jobs

Use the existing Mamadev Bakery staging project, reference `xioavpiakcvwxumpwvoe`. The signed 1.4.0 cash-checkout builds can be used for hosted catalogue, sign-in, cash and staff checks first. Razorpay and device push require their own staging configurations and new builds with the corresponding public flags. Weekly cash orders and in-app birthday reminders can be tested without Razorpay or FCM. [Staging rollout](DEPLOYMENT.md#roll-out-to-the-existing-supabase-staging-project)

## Access and values

| For | Owner input | Where it goes |
| --- | --- | --- |
| Supabase rollout | Staging project administration and a recoverable backup. A CLI operator can use an authorized session and the database password. | Supabase dashboard and the local CLI. |
| Storefront | The chosen HTTPS staging Web URL, with the current connected Web files deployed at that URL. | Client and Edge public URL settings. Set the Auth Site URL and recovery redirects on the same staging project. |
| Razorpay test mode | Test merchant access, an `rzp_test_…` key ID and matching secret, plus a dedicated test webhook secret. | Razorpay's test dashboard and the staging Edge Function secret store. |
| FCM | One dedicated Firebase project, FCM HTTP v1 access for a service account, and public settings for the first platform you want to test. | Service-account JSON goes into the staging Edge Function secret store. Firebase app identifiers and public configuration go into the client build. |
| HTTP jobs | Two distinct random secrets of at least 32 characters, one for payment reconciliation and one for notifications. | Copy each secret to its corresponding Edge secret and Vault entry. An operator can generate both without a provider account. |

The local staging rollout deploys the three functions. Put runtime payment and FCM credentials directly into Supabase Edge Secrets or use a private CLI env file outside the repository. Keep the database password, management token, webhook secret, service keys, and service-account JSON out of chat, GitHub, screenshots, and build variables.

### Razorpay test checkout

In **Edge Functions → Secrets**, set these values on staging. Use the same deployed Web origin for the storefront and checkout page.

| Name | Staging value |
| --- | --- |
| `RAZORPAY_MODE` | `test` |
| `RAZORPAY_KEY_ID` and `RAZORPAY_KEY_SECRET` | Test key ID starting with `rzp_test_` and its matching secret |
| `RAZORPAY_WEBHOOK_SECRET` | Test webhook signing secret used in Razorpay |
| `RAZORPAY_STOREFRONT_URL` | Exact HTTPS URL of the deployed staging storefront |
| `RAZORPAY_CHECKOUT_URL` | Checkout file on that storefront, ending in `/razorpay-checkout.html` |
| `RAZORPAY_CALLBACK_URL` | `https://xioavpiakcvwxumpwvoe.supabase.co/functions/v1/razorpay-checkout` |
| `RAZORPAY_RECONCILE_SECRET` | Random reconciliation scheduler secret |

Deploy `razorpay-checkout` and `razorpay-webhook` from the reviewed revision. In Razorpay **Test Mode**, configure the webhook at the staging Edge URL ending in `/functions/v1/razorpay-webhook`. Subscribe to `payment.captured`, `refund.processed`, and `refund.failed`. Confirm the test merchant captures successful test payments, since an authorization alone does not fulfil an order. The Edge callback adds its own `action=callback` parameter. The endpoints verify a signed callback or webhook, a signed-in buyer, a scoped checkout ticket, or a scheduler secret according to the request type. Their gateway JWT verification setting comes from `supabase/config.toml`.

Build and serve the staging Web checkout page with `ENABLE_RAZORPAY=true`. The Web build generates the public checkout configuration file. Use the same client flag on Android if checking Android checkout. Enable the staging database’s `razorpay` flag after the test keys, provider, HTTPS page, and reconcile job are configured. Exercise capture and replay, a failed or abandoned attempt, resume, reservation expiry and stock restoration, and an eligible staff refund. Record local order IDs and redacted provider status with the evidence. Use [Razorpay test payment methods](https://razorpay.com/docs/payments/payments/test-card-details/).

### Firebase Cloud Messaging

Deploy `bakery-notifications` from the same revision. Set `BAKERY_FCM_SERVICE_ACCOUNT` to the Firebase service-account JSON as one Edge secret and `BAKERY_NOTIFICATION_WORKER_SECRET` to its distinct random value. Optionally set `BAKERY_NOTIFICATION_APP_URL` to the staging HTTPS storefront URL for Web links.

Choose a first device or browser. Supply the project ID and messaging sender ID and the matching app ID and public Firebase API key from [.env.example](../.env.example). Add the public VAPID key for Web. For Android, register the application ID actually being built. The default staging application ID is `in.smartbakery.smart_bakery`. For iOS, an Apple team, push entitlement and Firebase APNs authentication are also needed. Rebuild with `ENABLE_PUSH_NOTIFICATIONS=true`.

Once the notification job is ready, enable the staging `notifications` flag. Start with a disposable buyer and opt in on their device. Place a cash order and have staff advance it through confirmation, preparation, dispatch and delivery. Check the in-app inbox, actual device receipt, tap destination, disabling push and sign-out. Repeat with the app in the background, and after relaunch. For offers, require account-level offer consent as well as device push consent, staging `marketing` and `coupons`, and the customer build’s `ENABLE_COUPONS=true`. Try one announced staging coupon and verify an opted-out account receives no offer. [Firebase Android message handling](https://firebase.google.com/docs/cloud-messaging/flutter/receive)

## Install and activate jobs

In the staging project enable **Cron** (`pg_cron`). The external provider jobs also require **pg_net** and **Vault**. Add the following Vault entries in the dashboard without exposing their values in SQL history.

- `mamadev_staging_razorpay_reconcile` holds the same value as `RAZORPAY_RECONCILE_SECRET`.
- `mamadev_staging_notification_worker` holds the same value as `BAKERY_NOTIFICATION_WORKER_SECRET`.

To prepare only the weekly-order and birthday jobs, run [staging_in_app_cron.sql](../deploy/staging_in_app_cron.sql) in the verified staging SQL Editor. It reports aggregate due candidates, preserves existing schedules, and installs only missing in-app jobs with `active = false`. If it reports `cron_installed: false`, enable Supabase Cron before rerunning. Before an activation test, verify that only the dedicated fixtures would be due. The batch jobs run for every eligible account.

After the migration rollout, inspect existing jobs in **Integrations → Cron** and avoid overlapping schedules for the same functions. Run [staging_schedulers.sql](../deploy/staging_schedulers.sql) in the verified staging SQL Editor. It installs four paused jobs. Reapplying the script updates the named jobs and pauses them. Activate each job from Cron after its prerequisites and test data are ready.

| Job | Interval | To verify |
| --- | --- | --- |
| `mamadev-staging-payment-reconcile` | Every minute | With test credentials and a disposable unpaid reservation, confirm expiry returns the stock and the Edge log reports healthy gateway configuration. Also verify captured and refunded statuses against the test dashboard. |
| `mamadev-staging-notification-worker` | Every minute | With a staged notification and subscriber, verify the job reaches the worker, reports delivery, and the intended device receives it. |
| `mamadev-staging-weekly-orders` | Every 15 minutes | Enable `recurring_orders`. Create one consented, staff-approved cash plan due on the Surat date. Check one order, no duplicates on a second run, and no new orders after the plan is stopped. |
| `mamadev-staging-birthday-reminders` | Hourly at minute 20 | Enable `birthday_reminders`. Save an upcoming birthday on one expendable account and opt in. Check one inbox reminder across repeated runs and opt out. FCM can be checked separately. |

A successful HTTP enqueue from Cron confirms that the request was queued. Check the corresponding Edge Function logs and the application result to confirm it actually ran. A missing or incorrectly sized Vault value results in no HTTP enqueue. Verify that each required Vault entry exists in the dashboard. The application’s weekly and birthday checks use the date in Asia/Kolkata regardless of the database scheduler’s time zone.

Pause each job from Cron when its staging test is finished. Pause new online checkout with the database flag before changing provider settings. If any test reservations or refunds remain, keep reconciliation running with the test credentials until they settle. Review active plans after a database restore before reactivating recurring work.
