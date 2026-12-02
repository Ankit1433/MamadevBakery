# Bakery backend

## Local Supabase

From the repository root with Docker running and the Supabase CLI installed, run `supabase start` and then `supabase status`. The CLI applies migrations and initial seed on a fresh database. `supabase db reset` recreates the local database with the sample catalogue and clears local users and orders.

Use the API URL and client publishable (or anon) key from the CLI when building Flutter. Enable your app's production authentication redirect URLs in Supabase. Email confirmation is enabled by default. For local signup mail, open the inbucket URL displayed by `supabase status`.

After the staff member signs up and confirms their email, grant their role using the SQL editor with a database owner account.

```sql
insert into public.roles (user_id, role)
select id, 'admin' from auth.users where lower(email) = lower('staff@example.com')
on conflict (user_id, role) do nothing;
```

Staff can revoke the authorization by deleting that user's row in the SQL editor. The database checks staff membership on every privileged call. A Flutter admin route or profile field does not grant staff permissions.

## Hosted deployment

Run `supabase link --project-ref YOUR_PROJECT_REF` and `supabase db push` from this repository. Migrations create the production schema, policies, settings and public product-image bucket. The local seed contains illustrative products, expiry dates and delivery service areas. Load it into a disposable development project or replace it with the bakery's catalogue and locality rules before launch. Keep the service role and database credentials on the server. Use only the client key in Flutter.

## Checkout and inventory

The server uses catalogue prices and quantities from unexpired batches, matches delivery addresses against configured locality phrases, and applies the zone's minimum and fee. Manual locality matching relies on the supplied address. Staff should verify the actual destination before dispatch. When locality names overlap, the most specific match takes precedence and unresolved ties are rejected. Local delivery accepts a preferred time. A booked, capacity-limited slot uses a server-managed slot ID.

An order request ID is scoped to the signed-in user and can be retried with the same basket. Online and checkout-counter orders lock the same product rows before deducting batches in expiry order. Cancellation restores the original stock allocations. Counter sales settle immediately. Staff settle collected cash separately from fulfillment and record manual refunds after returning funds. The checkout service permits five newly placed customer orders per account per 10 minutes.

All money columns use whole paise. The order preserves the unit selling and purchase price used at placement. A shopper can see their own order amounts. Supplier cost is available only to staff through the administrative repository endpoints.

## Optional features

Staff configure growth rules in **Admin → Growth**. The database controls coupons, combos, society scheduling, loyalty, referrals, recurring plans and bulk enquiries. The coupon control also needs the client build flag. Create or import a catalogue product before assigning its component recipe. A society slot belongs to a delivery zone, and the checkout address must include the society name and an eligible locality. The checkout holds a slot lock and checks the remaining capacity.

Customers can consent to a recurring cash plan. Staff approve a plan before its first generated order. A server scheduler can call `generate_due_growth_recurring(20)` under a trusted role. Use an independently reviewed staging schedule before enabling it in production. The existing staff action can generate individual due plans. Office and celebration enquiries carry a requested date for staff review. Staff arrange the confirmed booking with the customer.

## Razorpay and notifications

Apply the migrations and deploy both Razorpay functions to staging, then configure the test key pair, provider signing secret, HTTPS URLs and reconciliation secret as documented. The gateway verifies callbacks and webhooks server-side. Reservations use the existing order and inventory allocation transaction. Reconciliation releases unpaid stock and records or refunds verified late captures. Staff request full refunds for eligible paid orders.

Schedule the checkout function with the private `x-bakery-reconcile-secret` header and `{"action":"reconcile"}` body. Use separate staging and live credentials. Live activation requires approval and a staging acceptance pass. [Razorpay configuration](../docs/DEPLOYMENT.md#razorpay)

The notification outbox records order lifecycle events. Push registration requires consent and an authenticated customer. Deploy `bakery-notifications` and have the scheduler POST with the dedicated `x-bakery-notification-secret` header. The worker claims bounded batches, verifies active registration and records delivery outcomes. Configure the Firebase service account and public client settings for the intended platform. [Notification configuration](../docs/DEPLOYMENT.md#firebase-cloud-messaging)

Delivery records support manual dispatch and an external booking reference. Staff arrange the courier directly.
