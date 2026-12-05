# Mamadev Bakery v1.4 hosted acceptance

Run time in Surat: 2026-12-04 16:21 IST

The operator reported 49 hosted migrations and applied the three dedicated QA staff grants. Direct staging HTTPS requests verified all five identities and the expected roles. The tests used synthetic orders, stock, suppliers, and addresses. The report omits credentials, identifiers and personal data.

| ID | Case | Expected | Actual | Status |
| --- | --- | --- | --- | --- |
| P-01 | Staging connection | The approved staging Auth HTTPS endpoint responds. | Auth health endpoint responded. | Pass |
| P-10 | Anonymous order isolation | Anonymous callers cannot query order records. | The API denied anonymous access before delivering order data. | Pass |
| A-CUSTOMER_1 | CUSTOMER_1 authentication | Dedicated confirmed account signs in. | Confirmed account signed in. | Pass |
| A-CUSTOMER_2 | CUSTOMER_2 authentication | Dedicated confirmed account signs in. | Confirmed account signed in. | Pass |
| A-OWNER | OWNER authentication | Dedicated confirmed account signs in. | Confirmed account signed in. | Pass |
| A-CASHIER | CASHIER authentication | Dedicated confirmed account signs in. | Confirmed account signed in. | Pass |
| A-INVENTORY | INVENTORY authentication | Dedicated confirmed account signs in. | Confirmed account signed in. | Pass |
| P-02 | Five account role assignments | Exact customer, owner, cashier and inventory permissions. | Two customer accounts and the three dedicated staff roles match. | Pass |
| C-01 | Customer catalogue visibility | Active products without private costs. | Customer catalogue returned active products with restricted cost omitted. | Pass |
| P-03 | Customer denied staff orders | Staff order list denies customer access. | Server denied with SQLSTATE 42501. | Pass |
| P-04 | Cashier denied owner management | Staff management denies cashier access. | Server denied with SQLSTATE 42501. | Pass |
| P-05 | Inventory denied cash close | Cash day report denies inventory access. | Server denied with SQLSTATE 42501. | Pass |
| P-06 | Cashier cannot elevate permissions | Role assignment denies cashier access before looking up the test-only identity. | Server denied with SQLSTATE 42501. | Pass |
| P-07 | Inventory cannot elevate permissions | Role assignment denies inventory access before looking up the test-only identity. | Server denied with SQLSTATE 42501. | Pass |
| C-02 | Cash pickup, cancellation and retry | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Synthetic order, server price, RLS and inventory checks passed. | Pass |
| C-03 | Cash on delivery and staff fulfillment | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Synthetic order, server price, RLS and inventory checks passed. | Pass |
| C-04 | Cross-customer address and order isolation | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Synthetic order, server price, RLS and inventory checks passed. | Pass |
| S-01 | Paid cash counter sale and stock movements | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Synthetic order, server price, RLS and inventory checks passed. | Pass |
| P-08 | Server pricing and duplicate cash submission | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Synthetic order, server price, RLS and inventory checks passed. | Pass |
| P-09 | Synthetic fixture cleanup | Cancel open orders, archive the product and remove the address. | Open orders are closed, the product is archived, and the address is removed. Completed records remain for reconciliation. | Pass |
| C-07A | Customer retention read | Each dedicated customer can read their own retention view. | Both dedicated accounts could read their retention view. | Pass |
| C-07B | Membership enrolment and pricing | A marked programme grants a bounded discount and can be left. | Confirmed enrollment and a bounded server discount, then cleared the test membership. | Pass |
| C-07C | Loyalty redemption and reversal | A retry posts one private debit and cancellation restores the point and stock. | Verified one point debit, retry identity, direct ledger denial and stock and balance restoration. | Pass |
| C-07D | Society group checkout | Two invited accounts place separate unpaid cash orders and cancellation restores stock. | Verified two separately owned unpaid cash orders, retry identity, and stock restoration after cancellation. | Pass |
| C-05 | Registration and email confirmation | A dedicated customer signs up and confirms access using the approved test inbox. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| C-06 | Customer search, cart, locale and repeat orders | Flutter renders search, cart, pickup quotes and repeat orders in English, Gujarati and Hindi. | All three languages passed on desktop, phone and tablet layouts. Repeat restored the marked item to the cart, and Hindi persisted after reload. | Pass |
| S-06 | Simple staff mode and fast checkout | Owner and cashier see only permitted actions. Shortcuts, held sale and recent receipts work. | Hosted menus and per-clerk recent receipt shortcuts passed. Customers and inventory staff were denied. The local Simple mode test passed. Held-sale recovery on a device remains open. | Partial |
| S-07 | Mixed tender, Udhar and store credit | Each amount is posted once, cash change is exact, and accounts reconcile. | Hosted cash/card, cash/Udhar, change, receipt retry and repayment passed. The operator also confirmed a positive store-credit payment with rollback. | Pass |
| S-08 | Item returns, exchanges and receipts | Stock, returns and each original tender reconcile with the signed-in role and receipt. | Hosted partial returns, original cash/card returns, receipt retries and cash exchanges in both directions passed. | Pass |
| I-03 | Barcode, stock, purchase and supplier workflow | Verify a unique test barcode, partial receipts, batches, and supplier payments. | Barcode and partial receiving passed in I-03A and I-03B. The operator also confirmed the supplier-payment and reversal checks with rollback. | Pass |
| I-04 | Inventory audit, customer balance, expenses and daily closing | Reviewed adjustments and ledgers agree with the exact Surat day and fixture amounts. | Stock review passed in I-04A. The operator confirmed store credit, expense reversal and the cash close with rollback. The hosted Udhar check confirmed zero residual debt. | Pass |
| U-01 | Hosted Flutter browser walkthrough | Check all five accounts and cover major screens, loading, errors and slow networks. | All five sign-ins and expected staff-route menus or denials passed. Multilingual customer workflows and slow-network catalogue recovery passed. Detailed staff workflow coverage remains open. | Partial |
| U-02 | Android emulator and physical device walkthrough | Test update integrity, language, TalkBack, slow network, scanner, printer and reconnect. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| P-11 | Concurrent duplicate checkout | Two identical concurrent submissions result in one order and stock debit. | Two concurrent requests returned one order ID and made one deduction. Cancellation restored the unit. | Pass |
| P-12 | Last item concurrency | One of two customers can order the last fixture unit. | Only one customer placed an order for the last unit. Stock reached zero without an oversell. | Pass |
| P-13 | Concurrent fixture cleanup | Cancel test orders and reverse archived stock. | Cancelled pending test orders. The concurrency fixture SKU is archived with zero remaining stock. | Pass |
| I-03A | Barcode onboarding and staff scope | Only inventory staff can register the inactive fixture barcode. | Confirmed the previously registered marked barcode. Cashier write was denied and the inactive SKU stayed outside the storefront. | Pass |
| I-04A | Stock count review and retries | Inventory submits and owner approves a marked batch count exactly once. | Inventory submitted and retried a count, self-approval was denied, and owner approval moved three units to two exactly once. | Pass |
| I-05 | Stock fixture reversal | Inactive fixture has zero remaining stock. | Fixture stayed inactive and a marked stock reversal left zero units. The audit trail remains. | Pass |
| I-03B | Partial receiving and invoice retries | Two deliveries of two items reconcile to one purchase order. | Two zero-cost shipment invoices received two units each. A retry did not duplicate the first receipt. | Pass |
| I-06 | Purchase cleanup | Supplier deactivated and zero residual stock. | Reversed the marked stock and deactivated the synthetic supplier. Zero-cost invoices remain for audit. | Pass |

| U-03 | Chromium customer sign-in and staff denial | Two customer accounts sign in through Flutter and cannot reach the staff menu. | Both customer sessions passed. Redacted screenshots capture the access denial. | Pass |
| U-04 | Chromium inventory menu | The inventory account signs in and sees only permitted sections. | The hosted role and visible inventory menu matched. | Pass |
| U-05 | Chromium owner menu | The owner signs in and can open the owner menu. | Owner signed in and saw the permitted staff sections after the browser test harness was corrected. | Pass |
| U-06 | Chromium cashier menu | The cashier signs in and sees only permitted sections. | Cashier signed in and saw only permitted staff sections after the browser test harness was corrected. | Pass |
| P-14 | Staff receipt scope | Restricted staff cannot read the owner’s counter receipt. | The cashier was denied another clerk's sale, invoice and returns endpoint. Inventory was also denied the sale. | Pass |
| S-07-POS | Synthetic split tender, item returns and cash exchanges | Exact tender, change, original-method returns, exchange difference and stock under cashier scope. | Cash/card split, ₹10 change, original tender allocation, +₹60/−₹60 cash exchanges, receipt replay and 11 residual units reconciled. No real payment or refund was exchanged. | Pass |
| S-07-POS-CLEANUP | Synthetic POS compensation | Archive and clear synthetic inventory, compensate receipts and verify the till net position. | Verified that no active marked product or synthetic stock remains and reconciled net cash/card through item returns. Gross receipts, returns, inventory and audit rows remain. | Pass |
| POS-RESTORE | Restore staging flags | Original values are restored on staging. | The affected flags were restored and re-read on staging. | Pass |
| C-07E | Growth fixture cleanup | All created fixtures are closed, removed or archived. | Deactivated marked settings, removed addresses and remaining stock, and closed any synthetic orders. | Pass |
| GROWTH-RESTORE | Restore staging flags | Original values are restored on staging. | The affected flags were restored and re-read on staging. | Pass |
| S-07-UDHAR | Synthetic cash and Udhar tender | Verify a single account charge, exact item-return repayment and zero residual account exposure. | A one-unit ₹60 fixture recorded ₹10 synthetic cash and ₹50 Udhar once. The item return repaid ₹50 of debt, offset ₹10 cash, and preserved zero store credit. | Pass |
| S-07-UDHAR-CLEANUP | Synthetic Udhar compensation | Return the fixture sale, restore zero account exposure, and archive the SKU. | The marked product is archived with no synthetic stock. The dedicated buyer has zero limit, zero debt and zero store credit. Net cash was restored. Gross receipt, account and audit records remain. | Pass |
| UDHAR-RESTORE | Restore staging flags | Original values are restored on staging. | The affected flags were restored and re-read on staging. | Pass |
| I-07 | Hosted financial and recurring-plan rollback | Verify finance and one planned order with no retained test records. | The operator reported the pass and rollback result from the staging SQL Editor. | Pass |
| U-07 | Throttled mobile catalogue recovery | Show loading, recover from a temporary catalogue failure, and load the real staging catalogue. | At 390 px and 140 ms added latency, loading appeared and a retry recovered from one injected catalogue error. | Pass |

## Evidence and remaining checks

- The staging API verified cash pickup, COD, staff fulfillment, counter sales, server pricing, customer data isolation and order retries. Open QA orders were cancelled, synthetic stock was reduced to zero, the temporary products and supplier were deactivated, and the synthetic address was removed. Completed test orders, zero-cost invoices and audit records remain for reconciliation.
- PostgreSQL regression, concurrency, local PostgREST, upgrades from 21, 30 and 39 migrations, and an isolated backup restore passed. The restore drill used a local fixture database. The hosted backup and restore remain deferred. [QA guide](QA.md)
- Approved temporary retail flags were restored after the hosted cash/card split, returns and exchange suite. Compensation returned the net cash/card position to baseline and cleared remaining marked stock. Synthetic gross records remain for audit. The separate growth window covered loyalty, membership and society fixtures. The loyalty runner initially attempted a direct read of the protected ledger. The rerun used the app’s balance RPC and separately verified direct ledger access was denied.
- The operator confirmed that the rollback-only SQL passed on hosted staging. It verified positive-balance store credit, supplier payment and reversal, expense reversal, an isolated cash close and generation of a single approved recurring order. The operator reported that the test records rolled back. Hosted email confirmation, deeper staff walkthroughs, and physical Android, scanner and printer workflows remain open. [Launch checklist](LAUNCH_CHECKLIST.md)
- Hosted customer Chromium passed English at 1440 px, Gujarati at 390 px, and Hindi at 820 px. The browser verified search, cart updates, cash pickup quotes, repeat orders, and language persistence without submitting a new order. The marked product returned to its archived, zero-stock state.
- The provider-enabled Flutter Web build passed local compilation with synthetic public config values. Hosted Razorpay test transactions, Firebase delivery and public HTTPS still require their provider or host configuration. The paused in-app Cron installer passed PostgreSQL checks with Cron stubs and still needs a hosted SQL Editor run. [Provider setup](STAGING_PROVIDERS.md) · [HTTPS runbook](STAGING_WEB.md)
