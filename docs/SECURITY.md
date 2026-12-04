# Security review

The database checks ownership and staff membership behind the admin route. Auth account metadata supplies the display name. Admin status comes from the protected `roles` table. Use an individual account for each staff member and revoke the role when the person no longer needs access. Staff should complete email confirmation before receiving the role. [Backend setup](../supabase/README.md)

## Access and data

- The Flutter runtime accepts a Supabase publishable key or legacy anon token and validates the URL. A connected release can require the backend so it cannot fall back to local demo accounts. Service-role and secret keys belong in Edge or deployment secrets.
- RLS scopes shopper data to its owner. Order, stock, refund, settings and role mutations use controlled database routines. Tests audit RLS, fixed function search paths, supplier-cost visibility and the absence of client writes to privileged tables.
- Product photography is publicly readable. Use public product content in that bucket. Keep customer images, addresses, exported reports and backups within an authorized store workflow.
- Product upload code checks the filename extension against the JPG, PNG or WebP file signature and enforces the 5 MiB limit. Storage separately limits declared types and upload size, and only staff can write product images. The upload check identifies the format from its header. Hosted Storage behavior still needs acceptance with the deployed service.
- Card and UPI details are collected by the hosted Razorpay checkout. The server verifies signatures and authoritative payment details, matches paise and currency, and records repeat events idempotently. Keep gateway reconciliation and webhook keys in separate secret settings. Confirm gateway mode and merchant identity in staging before enabling live payments.
- Ask for notification permission after the shopper chooses push notifications. Use opt-in for marketing and honor unsubscribe. The FCM service account belongs to the worker and push contents should avoid sensitive order or address data.

## Release checks

The verification suite includes defensive tests for staff role assignment, private records, direct client writes, server-side prices, inventory concurrency, idempotency and recovery. Run the gateway and worker tests with controlled fixtures, then exercise configured staging services before handling real cash, payments or notification credentials. [QA guide](QA.md)

The original migration checksums and a disposable populated PostgreSQL upgrade check protect historical data. They compare Auth, role, address, catalogue, inventory, order, and payment rows after applying incremental migrations. They also verify that an order from the previous application build can be retried without another deduction, that another customer cannot see its order or address, and that staff retain access to the historical counter sale.

The GitHub Android updater resolves newer builds for the expected package to an immutable commit in the bakery artifact repository. It fetches a bounded response over HTTPS without following manifest redirects. On 1.3 and later it compares the canonical version name from the installed package as well as the Android build number. A rebuilt patch with the same displayed version can still qualify when the build number increases. Verify the package ID, version code, supported architecture, and existing signing certificate before publishing its feed. Compare the downloaded APK with the release checksum. Android enforces signature continuity on installation. [Release procedure](DEPLOYMENT.md#github-apk-updates-for-android-staging)

Publish the storefront over HTTPS. The Web container is read-only with an unprivileged service user and only its reverse proxy needs a public listener. Store signing keys, backup connections and service secrets outside the application build. Review staff access and server logs on the operator's schedule. [Deployment](DEPLOYMENT.md)

## Advanced counter, spreadsheets and loyalty

Offline counter receipts stay provisional. A durable client transaction ID is bound to the submitting clerk and the cart. The server rechecks expected unit prices and uses inventory locks shared by online checkout and the counter. Parallel PostgreSQL sessions verified one winner for the last unit. A full counter return uses the existing refund path and records a single credit note.

The catalogue workbook parser has compressed and expanded size limits. The upload preview checks workbook structure and rejects formulas, external relationships and embedded macros. Barcode cells must contain text so their numeric-looking values retain leading zeros. The database validates proposed rows before accepting an import. Flutter tests cover these spreadsheet entry points.

Loyalty redemption is limited to qualifying checkouts. PostgreSQL locks the account ledger, calculates the paise credit under the configured margin rules, and handles expiry and reversal. Optional online redemption also requires the provider flag. Provider tests run with fixtures. [Feature acceptance](ACCEPTANCE.md#functional-staging-release-130)

## v1.4 acceptance boundaries

- Simple mode and advanced mode use the same server authorization. Verify each identity with its own staging token and read the effective role from the server. The test matrix covers staff reports and settings, inventory and accounting separation, customer ownership, direct table grants and attempts to assign roles without owner access.
- Mixed tender can include cash, verified manual UPI, card, Udhar and store credit. The server checks integer amounts against the exact sale total and reconciles refunds to their original tender. Manual UPI is a cashier attestation after checking the merchant account. An entered reference or a customer screenshot carries no settlement authority.
- The release rehearsal checks all 39 baseline migration files by SHA-256. Populated fixtures preserve a legacy staff account, converted counter sale, invoice, part return, Udhar repayment and store-credit ledger after applying the candidate migrations. The archive drill restores disposable data and detects a changed manifest or mismatched project.
- Hosted results require dedicated identities, approved fixture data and redacted evidence. Keep test account credentials, sessions, actual sales and contact details outside screenshots and reports. Record physical upgrade installation, barcode scanning and receipt printing separately. [QA evidence procedures](QA.md#staging-acceptance-evidence)
