# Shop operations

Open the staff console at `/#/admin` on Web or from the app’s account screen. Sign in with a Supabase user assigned the `admin` role. Use a local Supabase project to practice against a disposable database. The standalone demo provides counter billing, keyboard barcode entry, sample inventory and receipt export. Purchases, cash closing, CSV import, delivery cost and public storefront settings use the connected database.

## Receive purchases and check stock

1. Open **Purchases**, select **Add supplier**, and enter the supplier’s name.
2. Select **Receive purchase**. Enter the supplier, invoice number and invoice date.
3. For each item, select the product, enter its quantity and per-unit purchase cost in rupees, and enter the printed expiry date if applicable. Use a separate line for each batch with a different expiry.
4. Save the invoice. The supply lines, inventory batches and stock movements commit together. An existing invoice number for the same supplier cannot be received again. The same unchanged request can be retried if the response is lost.
5. Check **Inventory → Stock history** for the receiving entry. Use **Adjust stock** with a reason for any later damage, waste or counting correction.

Use **Overview** to review low, expiring and expired stock. Set the expiry alert window in **Store settings** and edit a product’s low-stock threshold in **Products**. Remove expired or damaged items from sale and record the stock adjustment. Checkout excludes expired batches and uses expiry order when deducting available inventory. Receiving records the actual purchase cost on the invoice. Sales margin uses the product cost recorded at sale time. Update the product’s cost when it changes.

Use **Purchases → New purchase order** to record expected items before an invoice arrives. Open the pending order and check its outstanding quantities. Receive each shipment against that purchase order with its own invoice number and enter the expiry date for each batch. The server records stock and receipt history together. Review what remains before receiving the next shipment.

Use **Inventory → Stock batches → Discard stock** and select the exact batch and quantity for damaged or expired items. Include the reason. **Export stock CSV** saves the batch snapshot. In **Reports**, product revenue includes the product’s share of an order discount, and gross profit subtracts the cost saved on the order lines. Delivery contribution is reported separately.

## Import catalogue products

From **Products → Import CSV**, copy the sample header or select a UTF-8 CSV file. The file may contain up to 200 items and 250 KB.

```csv
name,category,barcode,price_paise,mrp_paise,cost_paise
Fresh test bread,Bread & buns,8901234567890,4500,5000,2600
```

Use an existing category name and write prices as whole paise. Keep barcode cells as text in a spreadsheet to preserve leading zeros. The upload inserts products as inactive, preserves existing products and stock, and rolls back the full file when any row fails. Review imported items, add stock, and activate them when ready.

## Scan and issue receipts

Save the barcode on the product record. In **Counter billing**, focus the product search field. Scan with a USB or Bluetooth scanner set to keyboard mode with an Enter suffix. Typed barcodes followed by Enter work the same way. A matching active, in-stock product adds one unit to the bill. Verify the amount and payment method before you record the sale.

For camera scanning, build Android or iOS with `--dart-define=ENABLE_CAMERA_SCANNER=true`. Give the app camera permission when prompted. The camera icon appears in the product barcode editor and counter search. Web uses keyboard scanners and typed barcodes.

After a sale, or from **Orders** later, choose **Save receipt PDF**. Open the saved A5 document in a PDF viewer to print or share it. **Copy order summary** provides a text alternative. Delivery addresses and customer phone numbers stay off the PDF receipt.

## Reconcile the cash drawer

1. Open **Cash close** and choose the Surat business date.
2. Review recorded cash received from counter, pickup, and delivery orders. Card and UPI collections are visible separately. Use **Record cash movement** for drawer deposits or withdrawals outside the order ledger. Record cash held by a rider as cash out until it is deposited.
3. Count the money physically in the drawer. Enter the opening float and counted cash. The database computes expected cash from the opening float, recorded cash collections, refunds and manual movements.
4. Save the closing. Explain a variance in the note. Earlier closings stay in the history when you save a correction. Refresh the date and review the figures if another staff member or a later payment changes the activity.

The cash view groups collections by the payment timestamp and refunds by the refund timestamp. Financial records are shown in INR. Incoming cash belongs in the drawer when it is collected, including when a payment is recorded on a different day from the order.

## Record delivery costs and update storefront settings

Use **Orders → Record delivery cost** to enter the actual rider or courier expense for a delivery. Open **Reports** to view and export fees, recorded expenses, and the contribution on completed deliveries with recorded costs. A blank cost stays outside the contribution calculation. Refunded orders contribute their recorded delivery cost without the refunded fee.

In **Store settings**, update the bakery name, WhatsApp number, address and published business hours. Save the WhatsApp number with country code and digits only. Turn off **Accepting online orders** to pause customer checkout. Counter billing is available during the pause. The published hours are informational. Use the pause switch to control checkout.

**Delivery zones** accepts covered locality names, the minimum order, standard fee, an optional free-delivery threshold, and preorder rules. The backend checks zone eligibility, minimum order and fees at checkout.

## Dispatch and confirm delivery

1. Confirm, prepare and pack the order in **Orders**.
2. Open **Delivery → Dispatch board**. Packed orders for the same society slot appear together. Confirm the destinations and slot before handing over the batch.
3. Choose **Dispatch order** or **Dispatch society batch**. Enter the rider and an optional booking reference. For an outside courier, arrange the booking with that provider and enter the reference from the booking.
4. After handoff, choose **Record proof of delivery** and select the handoff method. The board saves the method and time for staff. Record collected cash separately and enter any rider expense from the order.

Use **Delivery zones** on the same screen to manage service areas. Test Udhna Teen Rasta and Udhna Gam first, using a staging address and the configured minimum order. Confirm scheduled slot capacity and service coverage before enabling other areas.

## Manage offers and enquiries

Use **Growth** to configure coupons and component recipes. Checkout checks prices, stock, coupon limits and known merchandise cost before accepting the promotion. Use a component recipe for a ready-made festival hamper, or review custom festival hampers, birthday cakes, office packages and bulk orders as dated enquiries. Confirm the price and date with the customer before booking.

Review and approve weekly cash plans before their first order. Loyalty points accrue after qualifying orders and reverse on refunds. Customers can opt in to birthday reminders in their account and remove the saved day and month later.

Use **Growth → Coupon announcements** after Firebase and the notification job have passed staging tests. A customer must allow push on a device and separately opt into offers. Only an eligible active coupon is available for announcement. The shop can queue an announcement every 24 hours. The worker checks consent again before sending. An announcement reports queued devices. Check the worker log for delivery results.

## Advanced counter and accounting

On an approved Android till, enable the advanced counter feature after applying the staging upgrade. While connected, open **Counter billing** to cache the catalogue for that signed-in cashier. Use **Hold** for a basket you may resume later. A provisional bill has a local transaction ID. After reconnecting, synchronize it and wait for the server-confirmed order before treating its receipt as final. A price or stock conflict stays visible. Resolve it with staff before confirming another sale for that basket.

For a completed paid counter sale, use **Orders** to save a thermal PDF, print through an installed Android print service, or issue a full return and credit note. Check the original bill and stock before returning an order. Select the correct 58 or 80 mm media size in the printer settings. Keep using the existing PDF download if your printer has its own app.

In **Accounting**, review supplier invoices and register payments, approve a customer’s Udhar limit, post repayments, and record operating expenses. Correct entries through the ledger’s reversal mechanisms so the original history remains visible. **Inventory → Stock batches** supports physical counts. A different staff account reviews the count before it updates stock. [Deployment and rollback](DEPLOYMENT.md)

In **Analytics**, enable reporting for authorized staff and choose the date range and period. Compare sales and expenses against the order and cash records before closing. Purchase suggestions and projected demand use recorded history and are separate from booked sales. Export CSV or PDF when you need a copy. The figures are management reports and estimates.

After applying the upgrade, configure memberships, feedback, campaigns and points redemption in **Growth** as needed. Points redemption applies to eligible cash checkouts. Staff should explain store policy and show the customer their final quote before taking payment. Festival offers can be shared once the approved HTTPS storefront is available.


## Daily work in v1.3.0

Open **Overview** for the setup guide and daily tasks. Choose English, Gujarati, or Hindi from the language menu. Setup progress is saved on this device for the signed-in staff account. Use the guide to review store details, catalogue, opening stock, and counter checkout.

Use **Products** to preview a CSV or a values-only XLSX catalogue. Use **Inventory → Import opening stock** to preview a separate CSV by barcode, quantity and optional expiry date. Confirm only after comparing with the physical count. Opening stock applies to products with no batch history. Use a purchase receipt or a documented adjustment for later inventory changes. A failed import leaves the file unapplied. Retrying an unchanged confirmed request uses the original request ID.

### Retail checkout, returns and invoices

In an upgraded staging environment, open **Store settings** and enable **Retail counter operations** during authorized acceptance. **Counter billing → Retail setup** manages whole sale units relative to the product's base stock unit and the optional invoice template. Review the resulting base-unit quantities and final price before collecting payment. Use the account selector only for the intended customer and within the approved Udhar limit or available store credit. An account tender covers the whole sale. The account entry commits with the stock and sale, and the drawer records no cash for that tender.

Open the original completed counter receipt in **Orders**. Review the remaining quantity for every line, choose the items and quantities, and enter the reason. The return records a credit note. New item returns keep returned food out of available stock. For a cash exchange, select the replacement items and review the cash difference before confirming. The replacement consumes stock in the same transaction as the return. A return from an account sale adjusts the matching ledger. Store credit stays in that customer's account for spending at the counter, and the customer can see recent entries in their profile.

Compare the receipt and credit note with **Cash close**. Compare account sales and reversals with the Udhar or store-credit history. Update GST and HSN fields and the template in **Retail setup** only after reviewing how the shop invoices with a qualified tax professional. The fields are configurable invoice data. Professional verification is required before using them for commercial tax reporting.

### Society baskets, member benefits and reminders

In **Growth**, activate the approved society and group-basket settings. Customers create or join a group from **Cart** with an invitation code. Every member selects their own address and items, reviews their own price and pays cash on their own order for the same society slot. Customers see only their own basket and payment status. Staff settle each order using the normal order workflow.

Staff manage member benefits from **Growth** and can enable the additional referral checks. Eligibility, discounts, inventory and rewards are recalculated by the server. Online loyalty code can reserve points and reconcile them on expiry or refund. Razorpay remains disabled until a separate provider test is authorized.

Cart reminders go to the customer's in-app inbox after at least 24 hours of inactivity, with a seven-day cooldown. The app sends a cart-presence indicator only after the customer opts in. Turning the setting off from the cart removes its reminder entries. The scheduler remains inactive until acceptance. [Hosted and device checklist](LAUNCH_CHECKLIST.md#v130-hosted-and-physical-acceptance)

### Daily reporting and estimates

Enable **Business analytics** and open **Daily shop summary**. Choose Today or Yesterday in Surat time. Use **Edit daily goals** for a revenue target in rupees, a gross margin target in percent, or both. Clear a field to remove its goal for that date. The summary shows current stock and fulfilment alerts alongside the selected day's results.

Net revenue includes settled account sales and recorded returns. Use **Cash close** for cash actually received. Gross margin uses recorded merchandise costs, with delivery contribution reported separately. Reorder estimates need enough recorded selling history and exclude stock nearing expiry from planned availability. Review current supplier orders and actual counts before buying.

## Local checks

Run the PostgreSQL QA suite against a disposable database to exercise supplier receipt atomicity and idempotency, CSV rollback, staff access, storefront pause, cash reconciliation, and delivery contribution.

```sh
scripts/qa/db-docker.sh --verify-api
```

## Daily work in v1.4.0

Use **Simple mode** for the till, pending orders, stock, approved accounts, expenses and closing. Use **Advanced ERP mode** for settings, staff and approvals. Both modes use the active account's permissions. [Staff quick guide in English, Gujarati and Hindi](STAFF_QUICK_GUIDE.md)

In an upgraded store, an authorized owner can enable mixed payments in **Retail setup**. Enter each tender in whole paise through the rupee fields and verify the combined amount. For UPI, confirm receipt in the shop's bank or merchant app. Use the same pending reference when retrying after an interrupted response. Mixed return amounts are allocated against the original tender balances. Cash-only exchanges retain their existing workflow. Return receipts and daily cash close show the resulting movements.

In **Products**, inspect selling price, cost and MRP history before adjusting prices. Existing orders and purchase receipts retain their recorded amounts. Assign unique primary and alternate barcodes, SKU and storage location as needed. Authorized staff can start a product form from an unknown barcode. Supply the product details from the item's label or invoice.

In **Accounting**, review outstanding balances and payment history. Set a due date and review a reminder draft before using manual sharing. Customer reminders require consent. In **Analytics**, choose a Surat business day and compare sales, tender collections, refunds, expenses and estimates with the till. Use the PDF or manually share the summary. [Staff permissions](PERMISSIONS.md)
