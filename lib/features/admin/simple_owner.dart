part of 'admin.dart';

enum _SimpleTask {
  bill(
    _Section.counter,
    'New bill',
    Icons.point_of_sale_outlined,
    'Add products, check the quantities, and confirm the payment.',
  ),
  scan(
    _Section.counter,
    'Scan product',
    Icons.qr_code_scanner,
    'Scan a product barcode or type it and press Enter to add one item.',
  ),
  sales(
    _Section.reports,
    'Today’s sales',
    Icons.currency_rupee,
    'Review today’s sales in Surat time. Use Daily closing for cash in the drawer.',
  ),
  orders(
    _Section.orders,
    'Pending customer orders',
    Icons.receipt_long_outlined,
    'Open an order to review its items and update its status.',
  ),
  stock(
    _Section.inventory,
    'Add stock',
    Icons.add_box_outlined,
    'Choose a product and use Adjust stock. Enter the quantity and why it changed.',
  ),
  credit(
    _Section.accounting,
    'Customer Udhar',
    Icons.account_balance_wallet_outlined,
    'Choose the customer account. Record repayments only after receiving the money.',
  ),
  suppliers(
    _Section.accounting,
    'Supplier payments',
    Icons.local_shipping_outlined,
    'Find the invoice, check the outstanding balance, and record the payment.',
  ),
  expenses(
    _Section.accounting,
    'Expenses',
    Icons.payments_outlined,
    'Enter the amount, date, and reason for a shop expense.',
  ),
  close(
    _Section.cashClose,
    'Daily closing',
    Icons.lock_clock_outlined,
    'Count the cash in the drawer. Compare it with the expected total before closing.',
  ),
  alerts(
    _Section.inventory,
    'Low-stock alerts',
    Icons.inventory_2_outlined,
    'Check low-stock products and compare the balances with the shelf.',
  );

  const _SimpleTask(this.section, this.label, this.icon, this.help);

  final _Section section;
  final String label;
  final IconData icon;
  final String help;
}

class _SimpleOwnerHome extends ConsumerWidget {
  const _SimpleOwnerHome({
    required this.copy,
    required this.allowedSections,
    required this.onTask,
    required this.onShop,
  });

  final _Copy copy;
  final Set<_Section> allowedSections;
  final ValueChanged<_SimpleTask> onTask;
  final VoidCallback onShop;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = _SimpleTask.values.where(
      (task) => allowedSections.contains(task.section),
    );
    final orders =
        allowedSections.contains(_Section.orders) ||
            allowedSections.contains(_Section.reports)
        ? ref.watch(adminOrdersProvider).valueOrNull
        : null;
    final products = allowedSections.contains(_Section.inventory)
        ? ref.watch(adminProductsProvider).valueOrNull
        : null;
    final today = _storeDay(DateTime.now());
    final pending = orders
        ?.where(
          (order) => order.fulfillment != Fulfillment.counter && _isOpen(order),
        )
        .length;
    final low = products
        ?.where(
          (product) => product.active && product.stock <= product.lowStock,
        )
        .length;
    final todaySales =
        orders != null && allowedSections.contains(_Section.reports)
        ? _SalesTotals(
            orders.where(
              (order) =>
                  _isSale(order) && _storeDay(_completedAt(order)) == today,
            ),
          )
        : null;
    final values = <_SimpleTask, String>{
      if (todaySales != null) _SimpleTask.sales: money(todaySales.revenue),
      if (pending != null) _SimpleTask.orders: '$pending',
      if (low != null) _SimpleTask.alerts: '$low',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          title: copy('Today at the bakery'),
          subtitle: _dateLabel(today),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 12.0;
            final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
            final tileMinimum = 166 * math.max(1.0, textScale);
            final columns = ((constraints.maxWidth + gap) / (tileMinimum + gap))
                .floor()
                .clamp(1, 3);
            final width =
                (constraints.maxWidth - (columns - 1) * gap) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final task in tasks)
                  SizedBox(
                    width: width,
                    child: _SimpleTaskButton(
                      key: ValueKey('simple-task-${task.name}'),
                      task: task,
                      title: copy(task.label),
                      subtitle: values[task],
                      onPressed: () => onTask(task),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        _Panel(
          padding: EdgeInsets.zero,
          child: ExpansionTile(
            key: const PageStorageKey('simple-owner-help'),
            leading: const Icon(Icons.help_outline),
            title: Text(copy('Help with daily tasks')),
            childrenPadding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
            children: [
              for (final task in tasks)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(copy(task.label)),
                  subtitle: Text(copy(task.help)),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: onShop,
            icon: const Icon(Icons.storefront_outlined),
            label: Text(copy('Back to shop')),
          ),
        ),
      ],
    );
  }
}

class _SimpleTaskButton extends StatelessWidget {
  const _SimpleTaskButton({
    required this.task,
    required this.title,
    required this.onPressed,
    this.subtitle,
    super.key,
  });

  final _SimpleTask task;
  final String title;
  final String? subtitle;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final primary = task == _SimpleTask.bill;
    final label = Row(
      children: [
        Icon(task.icon, size: 26),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title),
              if (subtitle case final value?) ...[
                const SizedBox(height: 3),
                Text(
                  value,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ],
            ],
          ),
        ),
      ],
    );
    const shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(14)),
    );
    const padding = EdgeInsets.symmetric(horizontal: 16, vertical: 16);
    const minimumSize = Size(0, 76);
    return primary
        ? FilledButton(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              shape: shape,
              padding: padding,
              minimumSize: minimumSize,
              textStyle: const TextStyle(fontSize: 18),
            ),
            child: label,
          )
        : OutlinedButton(
            onPressed: onPressed,
            style: OutlinedButton.styleFrom(
              shape: shape,
              padding: padding,
              minimumSize: minimumSize,
              textStyle: const TextStyle(fontSize: 18),
            ),
            child: label,
          );
  }
}

class _SimpleTaskHelp extends StatelessWidget {
  const _SimpleTaskHelp(this.task, this.copy);

  final _SimpleTask task;
  final _Copy copy;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: _Panel(
      padding: const EdgeInsets.all(12),
      child: Row(
        children: [
          const Icon(Icons.info_outline),
          const SizedBox(width: 10),
          Expanded(child: Text(copy(task.help))),
        ],
      ),
    ),
  );
}

const _simpleStaffCopy = <String, (String, String)>{
  'Simple mode': ('સરળ મોડ', 'सरल मोड'),
  'Advanced ERP mode': ('વિગતવાર ERP મોડ', 'विस्तृत ERP मोड'),
  'Switch to Simple mode': ('સરળ મોડ ખોલો', 'सरल मोड खोलें'),
  'Switch to Advanced ERP mode': (
    'વિગતવાર ERP મોડ ખોલો',
    'विस्तृत ERP मोड खोलें',
  ),
  'Simple mode is on.': ('સરળ મોડ ચાલુ છે.', 'सरल मोड चालू है।'),
  'Advanced ERP mode is on.': (
    'વિગતવાર ERP મોડ ચાલુ છે.',
    'विस्तृत ERP मोड चालू है।',
  ),
  'Back to daily tasks': ('દૈનિક કામ પર પાછા જાઓ', 'रोज़ के काम पर लौटें'),
  'Help with daily tasks': ('દૈનિક કામ માટે મદદ', 'रोज़ के काम में मदद'),
  'New bill': ('નવું બિલ', 'नया बिल'),
  'Scan product': ('ઉત્પાદન સ્કૅન કરો', 'उत्पाद स्कैन करें'),
  'Today’s sales': ('આજનું વેચાણ', 'आज की बिक्री'),
  'Pending customer orders': ('બાકી ગ્રાહક ઓર્ડર', 'लंबित ग्राहक ऑर्डर'),
  'Add stock': ('સ્ટોક ઉમેરો', 'स्टॉक जोड़ें'),
  'Customer Udhar': ('ગ્રાહકનું ઉધાર', 'ग्राहक का उधार'),
  'Supplier payments': ('સપ્લાયરને ચુકવણી', 'सप्लायर को भुगतान'),
  'Expenses': ('ખર્ચ', 'खर्च'),
  'Daily closing': ('દૈનિક હિસાબ બંધ કરો', 'दिन का हिसाब बंद करें'),
  'Low-stock alerts': ('ઓછા સ્ટોકની સૂચના', 'कम स्टॉक की सूचना'),
  'Add products, check the quantities, and confirm the payment.': (
    'ઉત્પાદનો ઉમેરો, જથ્થો તપાસો અને ચુકવણીની પુષ્ટિ કરો.',
    'उत्पाद जोड़ें, मात्रा जाँचें और भुगतान की पुष्टि करें।',
  ),
  'Scan a product barcode or type it and press Enter to add one item.': (
    'એક વસ્તુ ઉમેરવા માટે તેનો બારકોડ સ્કૅન કરો અથવા લખીને Enter દબાવો.',
    'एक सामान जोड़ने के लिए उसका बारकोड स्कैन करें या टाइप करके Enter दबाएँ।',
  ),
  'Review today’s sales in Surat time. Use Daily closing for cash in the drawer.': (
    'સુરતના સમય પ્રમાણે આજનું વેચાણ જુઓ. ગલ્લાની રોકડ માટે દૈનિક હિસાબ જુઓ.',
    'सूरत के समय के अनुसार आज की बिक्री देखें। गल्ले की नकदी के लिए दिन का हिसाब देखें।',
  ),
  'Open an order to review its items and update its status.': (
    'ઓર્ડર ખોલો, વસ્તુઓ તપાસો અને તેની સ્થિતિ બદલો.',
    'ऑर्डर खोलें, सामान जाँचें और उसकी स्थिति बदलें।',
  ),
  'Choose a product and use Adjust stock. Enter the quantity and why it changed.':
      (
        'ઉત્પાદન પસંદ કરીને સ્ટોક બદલો. જથ્થો અને બદલવાનું કારણ લખો.',
        'उत्पाद चुनकर स्टॉक बदलें। मात्रा और बदलाव का कारण लिखें।',
      ),
  'Choose the customer account. Record repayments only after receiving the money.': (
    'ગ્રાહકનું ખાતું પસંદ કરો. પૈસા મળ્યા પછી જ ઉધારની ચુકવણી નોંધો.',
    'ग्राहक का खाता चुनें। पैसे मिलने के बाद ही उधार की भुगतान राशि दर्ज करें।',
  ),
  'Find the invoice, check the outstanding balance, and record the payment.': (
    'બિલ શોધો, બાકી રકમ તપાસો અને ચુકવણી નોંધો.',
    'बिल ढूँढें, बकाया राशि जाँचें और भुगतान दर्ज करें।',
  ),
  'Enter the amount, date, and reason for a shop expense.': (
    'દુકાનના ખર્ચની રકમ, તારીખ અને કારણ લખો.',
    'दुकान के खर्च की राशि, तारीख और कारण लिखें।',
  ),
  'Count the cash in the drawer. Compare it with the expected total before closing.': (
    'ગલ્લાની રોકડ ગણો. હિસાબ બંધ કરતાં પહેલાં તે અપેક્ષિત રકમ સાથે સરખાવો.',
    'गल्ले की नकदी गिनें। हिसाब बंद करने से पहले उसे अपेक्षित राशि से मिलाएँ।',
  ),
  'Check low-stock products and compare the balances with the shelf.': (
    'ઓછા સ્ટોકવાળી વસ્તુઓ તપાસો અને તેમનો જથ્થો શેલ્ફ પરના જથ્થા સાથે સરખાવો.',
    'कम स्टॉक वाले उत्पाद देखें और उनकी मात्रा शेल्फ़ पर रखे सामान से मिलाएँ।',
  ),
  'Entry saved.': ('નોંધ સાચવાઈ.', 'प्रविष्टि सहेजी गई।'),
  'Credit limit saved.': ('ઉધારની મર્યાદા સાચવાઈ.', 'उधार की सीमा सहेजी गई।'),
  'Your staff account does not have permission for this action.': (
    'આ કામ કરવા માટે તમારા સ્ટાફ ખાતાને પરવાનગી નથી.',
    'आपके स्टाफ़ खाते को इस काम की अनुमति नहीं है।',
  ),
  'Sign in again and reopen this page.': (
    'ફરી સાઇન ઇન કરીને આ પેજ ખોલો.',
    'फिर साइन इन करके यह पेज खोलें।',
  ),
  'Refresh this page and review the current details before trying again.': (
    'ફરી પ્રયત્ન કરતાં પહેલાં પેજ તાજું કરો અને હાલની વિગતો તપાસો.',
    'फिर कोशिश करने से पहले पेज रीफ़्रेश करें और मौजूदा जानकारी जाँचें।',
  ),
  'This tool needs a database update. Ask the owner for help.': (
    'આ સાધન માટે ડેટાબેઝ અપડેટ કરવો પડશે. માલિકની મદદ લો.',
    'इस सुविधा के लिए डेटाबेस अपडेट चाहिए। मालिक से मदद लें।',
  ),
  'Split payment': ('ચુકવણી વહેંચો', 'भुगतान बाँटें'),
  'Split payments': ('વહેંચેલી ચુકવણી', 'बँटे हुए भुगतान'),
  'Enable split payments': (
    'વહેંચેલી ચુકવણી ચાલુ કરો',
    'बँटा हुआ भुगतान चालू करें',
  ),
  'Cash received': ('મળેલી રોકડ', 'मिली नकदी'),
  'Change to return': ('પાછા આપવા છૂટા પૈસા', 'लौटाने के लिए खुले पैसे'),
  'Enter exact payment amounts': (
    'ચુકવણીની ચોક્કસ રકમ લખો',
    'भुगतान की सही रकम लिखें',
  ),
  'I verified the UPI amount in the shop’s bank or merchant app.': (
    'મેં દુકાનની બેંક અથવા વેપારી ઍપમાં UPIની રકમ તપાસી છે.',
    'मैंने दुकान के बैंक या मर्चेंट ऐप में UPI की रकम जाँची है।',
  ),
  'Favorites': ('મનપસંદ', 'पसंदीदा'),
  'Frequently sold': ('વારંવાર વેચાતી વસ્તુઓ', 'अक्सर बिकने वाला सामान'),
  'Recent counter bills': ('કાઉન્ટરના તાજેતરના બિલ', 'काउंटर के हाल के बिल'),
  'Add to favorites': ('મનપસંદમાં ઉમેરો', 'पसंदीदा में जोड़ें'),
  'Remove from favorites': ('મનપસંદમાંથી કાઢો', 'पसंदीदा से हटाएँ'),
  'Add a customer account by email': (
    'ઈમેઇલથી ગ્રાહકનું ખાતું ઉમેરો',
    'ईमेल से ग्राहक खाता जोड़ें',
  ),
  'Find account': ('ખાતું શોધો', 'खाता ढूँढें'),
};
