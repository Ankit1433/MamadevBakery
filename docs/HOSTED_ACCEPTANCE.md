# Mamadev Bakery v1.4 hosted acceptance

Run time in Surat: 2026-12-04 15:19 IST

Screenshots are recorded separately after a signed-in workflow is reproduced. This API report contains no customer data, account identifiers or tokens.

| ID | Case | Expected | Actual | Status |
| --- | --- | --- | --- | --- |
| P-01 | Staging connection | The approved staging Auth HTTPS endpoint responds. | Auth health endpoint responded. | Pass |
| P-10 | Anonymous order isolation | Anonymous callers cannot query order records. | The API denied anonymous access before delivering order data. | Pass |
| A-CUSTOMER_1 | CUSTOMER_1 authentication | Dedicated confirmed account signs in. | Missing secure bindings TEST_CUSTOMER_1_EMAIL, TEST_CUSTOMER_1_PASSWORD | Blocked |
| A-CUSTOMER_2 | CUSTOMER_2 authentication | Dedicated confirmed account signs in. | Missing secure bindings TEST_CUSTOMER_2_EMAIL, TEST_CUSTOMER_2_PASSWORD | Blocked |
| A-OWNER | OWNER authentication | Dedicated confirmed account signs in. | Missing secure bindings TEST_OWNER_EMAIL, TEST_OWNER_PASSWORD | Blocked |
| A-CASHIER | CASHIER authentication | Dedicated confirmed account signs in. | Missing secure bindings TEST_CASHIER_EMAIL, TEST_CASHIER_PASSWORD | Blocked |
| A-INVENTORY | INVENTORY authentication | Dedicated confirmed account signs in. | Missing secure bindings TEST_INVENTORY_EMAIL, TEST_INVENTORY_PASSWORD | Blocked |
| P-02 | Five account role assignments | Exact customer, owner, cashier and inventory permissions. | One or more dedicated sessions unavailable. | Blocked |
| C-01 | Customer catalogue visibility | Active products without private costs. | Dedicated authenticated session unavailable. | Blocked |
| P-03 | Customer denied staff orders | Staff order list denies customer access. | Dedicated authenticated session unavailable. | Blocked |
| P-04 | Cashier denied owner management | Staff management denies cashier access. | Dedicated authenticated session unavailable. | Blocked |
| P-05 | Inventory denied cash close | Cash day report denies inventory access. | Dedicated authenticated session unavailable. | Blocked |
| P-06 | Cashier cannot elevate permissions | Role assignment denies cashier access before looking up the test-only identity. | Dedicated authenticated session unavailable. | Blocked |
| P-07 | Inventory cannot elevate permissions | Role assignment denies inventory access before looking up the test-only identity. | Dedicated authenticated session unavailable. | Blocked |
| C-02 | Cash pickup, cancellation and retry | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Cash fixture execution is waiting for dedicated account sessions and explicit fixture execution. | Blocked |
| C-03 | Cash on delivery and staff fulfillment | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Cash fixture execution is waiting for dedicated account sessions and explicit fixture execution. | Blocked |
| C-04 | Cross-customer address and order isolation | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Cash fixture execution is waiting for dedicated account sessions and explicit fixture execution. | Blocked |
| S-01 | Paid cash counter sale and stock movements | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Cash fixture execution is waiting for dedicated account sessions and explicit fixture execution. | Blocked |
| P-08 | Server pricing and duplicate cash submission | Owner-visible ledger and stock agree with the marked synthetic quantities and payment. | Cash fixture execution is waiting for dedicated account sessions and explicit fixture execution. | Blocked |
| C-07A | Customer retention read | Both signed-in customers can read their own retention records. | Both dedicated customer sessions are required. | Blocked |
| C-07B | Membership enrollment and server discount | Enroll in a marked programme, verify its discount and clear the membership. | Dedicated sessions and explicit growth fixture execution are required. | Blocked |
| C-07C | Loyalty redemption, retry and reversal | Debit one point once, isolate the ledger and reverse the debit on cancellation. | Dedicated sessions and explicit growth fixture execution are required. | Blocked |
| C-07D | Society ownership, cash total and stock | Place and cancel one independently owned cash order per invited customer. | Dedicated sessions and explicit growth fixture execution are required. | Blocked |
| C-05 | Registration and email confirmation | A dedicated customer signs up and confirms access using the approved test inbox. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| C-06 | Customer search, cart, locale and repeat orders | Flutter renders search, cart, checkout and repeat orders in English, Gujarati and Hindi. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| S-06 | Simple staff mode and fast checkout | Owner and cashier see only permitted actions. Shortcuts, held sale and recent receipts work. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| S-07 | Mixed tender, Udhar and store credit | Each amount is posted once, cash change is exact, and accounts reconcile. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| S-08 | Item returns, exchanges and receipts | Stock, returns and each original tender reconcile with the signed-in role and receipt. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| I-03 | Barcode, stock, purchase and supplier workflow | New fixture SKU and barcode are unique. Partial receipts, batches and supplier entries reconcile. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| I-04 | Inventory audit, customer balance, expenses and daily closing | Reviewed adjustments and ledgers agree with the exact Surat day and fixture amounts. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| U-01 | Hosted Flutter browser walkthrough | Sanitized screenshots and results cover major screens, loading, errors and slow networks. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |
| U-02 | Android emulator and physical device walkthrough | Test update integrity, language, TalkBack, slow network, scanner, printer and reconnect. | Dedicated hosted workflow or physical evidence has not been recorded. | Blocked |

## Remaining blockers

The existing staging project is reachable. The authenticated runtime inputs are still absent. The reported hosted schema is 39 migrations. The v1.4.0 migrations, role and approval setup, and feature-specific fixtures require a separate approved rollout after backup verification. The runner performed anonymous checks only. Production readiness requires critical authenticated workflows and physical acceptance. [Operator runbook](STAGING_RUNBOOK.md) · [Device checklist](LAUNCH_CHECKLIST.md)
