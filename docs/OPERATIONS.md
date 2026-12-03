# Shop operations

Open the staff console at `/#/admin` on Web or from the app’s account screen. Sign in with a Supabase user assigned the `admin` role. Use a local Supabase project to practice against a disposable database. The standalone demo provides counter billing, keyboard barcode entry, sample inventory and receipt export. Purchases, cash closing, CSV import, delivery cost and public storefront settings use the connected database.

## Receive purchases and check stock

1. Open **Purchases**, select **Add supplier**, and enter the supplier’s name.
2. Select **Receive purchase**. Enter the supplier, invoice number and invoice date.
3. For each item, select the product, enter its quantity and per-unit purchase cost in rupees, and enter the printed expiry date if applicable. Use a separate line for each batch with a different expiry.
4. Save the invoice. The supply lines, inventory batches and stock movements commit together. An existing invoice number for the same supplier cannot be received again. The same unchanged request can be retried if the response is lost.
5. Check **Inventory → Stock history** for the receiving entry. Use **Adjust stock** with a reason for any later damage, waste or counting correction.

Use **Overview** to review low, expiring and expired stock. Set the expiry alert window in **Store settings** and edit a product’s low-stock threshold in **Products**. Remove expired or damaged items from sale and record the stock adjustment. Checkout excludes expired batches and uses expiry order when deducting available inventory. Receiving records the actual purchase cost on the invoice. Sales margin uses the product cost recorded at sale time. Update the product’s cost when it changes.

Use **Purchases → New purchase order** to record expected items before an invoice arrives. Open the pending purchase order and choose **Receive order** after matching its quantities to the invoice. Enter the invoice details and each line’s expiry date. The receipt updates the purchase, stock and movement history together. One matching invoice receives the order in full. For a partial shipment, use direct invoice receiving and cancel or replace the pending plan so the received quantities are recorded once.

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

## Local checks

Run the PostgreSQL QA suite against a disposable database to exercise supplier receipt atomicity and idempotency, CSV rollback, staff access, storefront pause, cash reconciliation, and delivery contribution.

```sh
scripts/qa/db-docker.sh --verify-api
```
