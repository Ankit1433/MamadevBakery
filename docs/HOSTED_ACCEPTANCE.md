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
| C-07A | Customer retention read | Both signed-in customers can read their own retention records. | Both dedicated accounts could read their retention view. | Pass |
| C-07B | Membership enrollment and server discount | Enroll in a marked programme, verify its discount and clear the membership. | The relevant membership, loyalty or society features are disabled on staging. | Blocked |
| C-07C | Loyalty redemption, retry and reversal | Debit one point once, isolate the ledger and reverse the debit on cancellation. | The relevant membership, loyalty or society features are disabled on staging. | Blocked |
| C-07D | Society ownership, cash total and stock | Place and cancel one independently owned cash order per invited customer. | The relevant membership, loyalty or society features are disabled on staging. | Blocked |
| C-05 | Registration and email confirmation | A dedicated customer signs up and confirms access using the approved test inbox. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| C-06 | Customer search, cart, locale and repeat orders | Flutter renders search, cart, checkout and repeat orders in English, Gujarati and Hindi. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| S-06 | Simple staff mode and fast checkout | Owner and cashier see only permitted actions. Shortcuts, held sale and recent receipts work. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| S-07 | Mixed tender, Udhar and store credit | Each amount is posted once, cash change is exact, and accounts reconcile. | Mixed and retail counter features are disabled on staging. The local database regression passed. | Blocked |
| S-08 | Item returns, exchanges and receipts | Stock, returns and each original tender reconcile with the signed-in role and receipt. | The retail counter feature is disabled on staging. The local database regression passed. | Blocked |
| I-03 | Barcode, stock, purchase and supplier workflow | Verify a unique test barcode, partial receipts, batches, and supplier payments. | Barcode and partial receiving passed in I-03A and I-03B. Supplier payments remain pending. | Partial |
| I-04 | Inventory audit, customer balance, expenses and daily closing | Reviewed adjustments and ledgers agree with the exact Surat day and fixture amounts. | Stock review passed in I-04A. Balance, expense and closing writes remain pending. | Partial |
| U-01 | Hosted Flutter browser walkthrough | Check all five accounts and cover major screens, loading, errors and slow networks. | Both customers signed in and were denied staff access. Inventory sign-in and visible menu passed. See the remaining browser cases below. | Partial |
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
| U-05 | Chromium owner menu | The owner signs in and can open the owner menu. | Chromium timed out. The owner signed in and passed role checks through the staging API. | Blocked |
| U-06 | Chromium cashier menu | The cashier signs in and sees only permitted sections. | The browser run did not complete password sign-in on repeat attempts. The cashier signed in and passed role checks through the staging API. | Fail |

## Evidence and remaining checks

- The staging API verified cash pickup, COD, staff fulfillment, counter sales, server pricing, customer data isolation and order retries. Open QA orders were cancelled, synthetic stock was reduced to zero, the temporary products and supplier were deactivated, and the synthetic address was removed. Completed test orders, zero-cost invoices and audit records remain for reconciliation.
- PostgreSQL regression, concurrency, local PostgREST, upgrades from 21, 30 and 39 migrations, and an isolated backup restore passed. The restore drill used a local fixture database. The hosted backup and restore remain deferred. [QA guide](QA.md)
- Mixed tender, Udhar, store credit, returns, exchanges, loyalty redemption, membership and society checkout still require hosted acceptance with the relevant test flags and fixtures.
- Hosted email confirmation, full multilingual browser workflows, supplier payments, expenses, customer balances, cash close, and physical Android, scanner and printer workflows remain open. [Launch checklist](LAUNCH_CHECKLIST.md)
- Razorpay test transactions, Firebase delivery, scheduled reminders and an HTTPS storefront require separate staging setup. [Provider setup](STAGING_PROVIDERS.md) · [HTTPS runbook](STAGING_WEB.md)
