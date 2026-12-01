# Implementation tracker

Phase 1 ships the complete local ordering loop first. Supabase owns the checkout transaction and authorizes every admin operation.

| Workstream | Owner | Delivery and acceptance |
| --- | --- | --- |
| Foundation | Lead | Flutter platform targets, contracts, router, persistent demo, Supabase adapter, integration and documentation |
| Storefront | Customer | Responsive browse, search, categories, details, cart, account, delivery and pickup, order history |
| Backend | Backend | Migrations, seed, RLS, transactional inventory, checkout, order status, manual dispatch and realtime |
| Operations | Admin | Protected dashboard, catalogue, stock, fulfillment, offline billing and sales workflows |
| Quality | QA | Unit and widget tests, end-to-end flow, database concurrency and access checks, performance review |

Integration order is domain and database contracts, feature screens and schema, then repository adapters and end-to-end verification. Provider integrations remain disabled until configured. Verify demo and database behavior independently, then verify the connected application wherever a Supabase stack is available.
