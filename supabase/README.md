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

The `store_settings` table controls backend flags. Coupons and society scheduling ship disabled. Coupon configuration and time-slot capacity validation are available in SQL when those features are enabled and configured. Counter billing is enabled by default. This schema includes foundations for loyalty, recurring orders, notifications and combo components.

Online checkout and Razorpay order creation require additional implementation. The included `razorpay-webhook` function checks the HMAC signature on the original body and records captured INR payments only for registered matching gateway orders. Keep the `razorpay` setting disabled until the complete payment flow has been configured and tested. A future deployment sets `RAZORPAY_WEBHOOK_SECRET` in the Edge Function's secrets and uses the Supabase-supplied `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`. JWT verification is disabled for this function because Razorpay authenticates via its signed webhook. Other database callers cannot invoke the protected capture RPC.

The delivery record supports manual dispatch and an external booking reference. Staff arrange any external courier directly.
