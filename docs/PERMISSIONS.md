# Staff permissions

| Capability | Owner | Administrator | Cashier | Inventory operator |
| --- | --- | --- | --- | --- |
| Counter billing and receipt lookup | All authorized counter records | All authorized counter records | Own counter receipts and billing | — |
| Customer order fulfilment and manual collection | Yes | Yes | Limited order view | — |
| Customer addresses, contact details and delivery dispatch | Yes | Yes | — | — |
| Counter returns and exchanges | Yes | Yes | Own counter receipts, subject to owner approval | — |
| Product, catalogue, barcode and batch operations | Yes | Yes | Sellable catalogue and public prices | Yes |
| Purchase orders and invoice receipt | Yes | Yes | — | Yes |
| Stock count review | Yes | Yes, subject to owner threshold | — | Submit and inspect |
| Credit terms, ledgers, supplier payments, expenses and financial reports | Yes | Yes, subject to owner approval where configured | Existing approved account tender by exact lookup | — |
| Operating and growth settings | Yes | Yes, subject to owner approval where configured | — | — |
| Staff access, staff audit history and approval thresholds | Yes | — | — | — |

The server derives staff access from an active record. UI sections use the same permissions. Every privileged action is checked again in PostgreSQL. Limited roles cannot use the legacy administrator path or read its raw orders and financial data. A cashier sees the order reference and amounts needed to process a customer order. The scoped order feed omits addresses, phones, private notes and unit costs. Cashier account lookup requires the customer's exact email, returns only approved checkout account details and creates an audit entry when matched. Purchase personnel can read receiving costs and invoice amounts needed to process deliveries.

## First owner and individual accounts

Release migrations preserve every existing administrator. They become the compatibility administrator role until an explicit grant overrides it. During an approved staging rollout, verify the intended existing administrator in Supabase Auth. A database operator can initialize the first owner from a trusted SQL session using the exact reviewed user UUID.

```sql
select bakery_private.bootstrap_staff_owner('APPROVED_EXISTING_ADMIN_UUID'::uuid);
```

The function rejects other candidates and a second bootstrap. The operator does this separately after account-role approval. The owner can then assign or deactivate existing individual Auth accounts through **Staff accounts**. Use separate confirmed sign-in accounts for staff and customers. The owner account cannot change its own role or activity. Restricted accounts and deactivated staff cannot elevate themselves or delete their retained staff identity through customer settings. A changed role is enforced server-side on the next action. Reopen the staff view or sign out and in to update navigation.

## Sensitive operations

**Approvals** lets an owner set thresholds for refunds, stock deltas, credit-limit changes, coupon discounts and membership discount percentages. Currency settings use whole paise. Stock uses whole units and membership uses whole percent. An empty threshold disables the corresponding approval requirement. An action above its configured threshold requires a single-use approval for the exact operation and acting staff member. Counter returns consider the cumulative amount returned on the original receipt.

When an approval is required, provide a reason and submit the request. The owner can approve or reject it in the queue. The staff member retries the same operation after approval. Changing details requires a new approval. Approved requests expire 24 hours after creation. The approval is consumed only when the operation commits. An owner executing a sensitive operation directly produces an audit event. The gateway job request is included in refund policy if the optional provider is enabled separately.

Cashier/account tender, inventory and role checks are enforced even when a client sends requests directly. Password sign-in audit records are deduplicated by the signed Auth session. The owner activity list also includes business operations which the application already audits. [Hosted acceptance checklist](LAUNCH_CHECKLIST.md)
