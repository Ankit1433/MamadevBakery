part of 'analytics_panel.dart';

String _translateAnalytics(String language, String english) {
  final translated = _copyByMessage[english] ?? _businessEditionCopy[english];
  return switch (language) {
    'gu' => translated?.$1 ?? english,
    'hi' => translated?.$2 ?? english,
    _ => english,
  };
}

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
const _segments = {
  'at_risk': 'At risk',
  'high_spend': 'High spend',
  'repeat': 'Repeat buyers',
  'recent': 'Recent buyers',
};

const _copyByMessage = <String, (String, String)>{
  'Business analytics': ('વ્યવસાય વિશ્લેષણ', 'व्यवसाय विश्लेषण'),
  'Business analytics is off.': (
    'વ્યવસાય વિશ્લેષણ બંધ છે.',
    'व्यवसाय विश्लेषण बंद है।',
  ),
  'Enable analytics': ('વિશ્લેષણ ચાલુ કરો', 'विश्लेषण चालू करें'),
  'Turn off analytics': ('વિશ્લેષણ બંધ કરો', 'विश्लेषण बंद करें'),
  'Analytics needs a connected store with the analytics migration.': (
    'વિશ્લેષણ માટે અપડેટ કરેલી જોડાયેલી દુકાન જરૂરી છે.',
    'विश्लेषण के लिए अपडेट की गई कनेक्टेड दुकान ज़रूरी है।',
  ),
  'Could not load analytics.': (
    'વિશ્લેષણ લોડ થયું નહીં.',
    'विश्लेषण लोड नहीं हो सका।',
  ),
  'The analytics action failed. Try again.': (
    'વિશ્લેષણની કાર્યવાહી થઈ નહીં. ફરી પ્રયાસ કરો.',
    'विश्लेषण की कार्रवाई विफल रही। फिर कोशिश करें।',
  ),
  'Completed sales and recorded refunds in Surat time.': (
    'પૂર્ણ થયેલાં વેચાણ અને નોંધાયેલા રિફંડ સુરતના સમય મુજબ છે.',
    'पूरी हुई बिक्री और दर्ज रिफ़ंड सूरत के स्थानीय समय के अनुसार हैं।',
  ),
  'Product and category sales and margins are before refunds.': (
    'વસ્તુ અને વર્ગના વેચાણ અને નફામાં રિફંડ પહેલાંના આંકડા છે.',
    'उत्पाद और श्रेणी की बिक्री तथा मार्जिन के आँकड़े रिफ़ंड से पहले के हैं।',
  ),
  'The operating estimate needs an expense ledger and a recorded cost for each selected delivery.': (
    'અંદાજ માટે ખર્ચ ખાતું અને દરેક પસંદ કરેલી ડિલિવરીનો નોંધાયેલ ખર્ચ જોઈએ.',
    'इस अनुमान के लिए खर्च का खाता और हर चुनी गई डिलीवरी की दर्ज लागत चाहिए।',
  ),
  'Today': ('આજે', 'आज'),
  'Last 7 days': ('છેલ્લા ૭ દિવસ', 'पिछले ७ दिन'),
  'Last 30 days': ('છેલ્લા ૩૦ દિવસ', 'पिछले ३० दिन'),
  'Last 365 days': ('છેલ્લા ૩૬૫ દિવસ', 'पिछले ३६५ दिन'),
  'Daily': ('દૈનિક', 'दैनिक'),
  'Weekly': ('સાપ્તાહિક', 'साप्ताहिक'),
  'Monthly': ('માસિક', 'मासिक'),
  'Yearly': ('વાર્ષિક', 'वार्षिक'),
  'Export CSV': ('CSV નિકાસ કરો', 'CSV निर्यात करें'),
  'Save PDF summary': ('PDF સારાંશ સાચવો', 'PDF सारांश सहेजें'),
  'Merchandise after discounts': (
    'ડિસ્કાઉન્ટ પછી વસ્તુઓનું વેચાણ',
    'छूट के बाद सामान की बिक्री',
  ),
  'Delivery fees': ('ડિલિવરી ફી', 'डिलीवरी शुल्क'),
  'Recorded refunds': ('નોંધાયેલા રિફંડ', 'दर्ज रिफंड'),
  'Net sales': ('ચોખ્ખું વેચાણ', 'शुद्ध बिक्री'),
  'Prior period': ('અગાઉનો સમયગાળો', 'पिछली अवधि'),
  'Gross margin before refunds': (
    'રિફંડ પહેલાનો કુલ નફો',
    'रिफंड से पहले सकल लाभ',
  ),
  'Estimated operating result': (
    'અંદાજિત સંચાલન પરિણામ',
    'अनुमानित परिचालन परिणाम',
  ),
  'Recorded operating expenses': ('નોંધાયેલ સંચાલન ખર્ચ', 'दर्ज परिचालन खर्च'),
  'Monthly sales target': ('માસિક વેચાણ લક્ષ્ય', 'मासिक बिक्री लक्ष्य'),
  'Edit target': ('લક્ષ્ય બદલો', 'लक्ष्य बदलें'),
  'Target in rupees': ('રૂપિયામાં લક્ષ્ય', 'लक्ष्य रुपये में'),
  'Enter a positive rupee amount.': (
    'રૂપિયામાં સકારાત્મક રકમ દાખલ કરો.',
    'रुपये में शून्य से अधिक राशि दर्ज करें।',
  ),
  'Clear target': ('લક્ષ્ય દૂર કરો', 'लक्ष्य हटाएँ'),
  'Sales trends': ('વેચાણના વલણો', 'बिक्री के रुझान'),
  'Product performance': ('વસ્તુ પ્રમાણે પરિણામ', 'उत्पाद के अनुसार प्रदर्शन'),
  'Category performance': (
    'શ્રેણી પ્રમાણે પરિણામ',
    'श्रेणी के अनुसार प्रदर्शन',
  ),
  'Peak hours': ('સૌથી વ્યસ્ત કલાકો', 'सबसे व्यस्त घंटे'),
  'Weekday activity': (
    'અઠવાડિયાના દિવસો મુજબ વેચાણ',
    'सप्ताह के दिन के अनुसार बिक्री',
  ),
  'Monday': ('સોમવાર', 'सोमवार'),
  'Tuesday': ('મંગળવાર', 'मंगलवार'),
  'Wednesday': ('બુધવાર', 'बुधवार'),
  'Thursday': ('ગુરુવાર', 'गुरुवार'),
  'Friday': ('શુક્રવાર', 'शुक्रवार'),
  'Saturday': ('શનિવાર', 'शनिवार'),
  'Sunday': ('રવિવાર', 'रविवार'),
  'Delivery contribution': ('ડિલિવરીનું યોગદાન', 'डिलीवरी का योगदान'),
  'deliveries priced': ('ડિલિવરીના ખર્ચ નોંધાયા', 'डिलीवरी की लागत दर्ज है'),
  'Contribution uses recorded delivery costs and related refunds.': (
    'યોગદાન નોંધાયેલા ડિલિવરી ખર્ચ અને સંબંધિત રિફંડ પરથી ગણાય છે.',
    'योगदान दर्ज डिलीवरी लागत और संबंधित रिफंड से निकाला जाता है।',
  ),
  'Inventory health': ('સ્ટોકની સ્થિતિ', 'स्टॉक की स्थिति'),
  'Stock is current. Turnover and expiry losses cover the selected period.': (
    'સ્ટોક હાલનો છે. ટર્નઓવર અને મુદત પૂરી થવાથી થયેલ નુકસાન પસંદ કરેલા સમયગાળાનું છે.',
    'स्टॉक वर्तमान है। टर्नओवर और एक्सपायरी नुकसान चुनी गई अवधि के हैं।',
  ),
  'Low stock': ('ઓછો સ્ટોક', 'कम स्टॉक'),
  'Dead stock': ('ન વેચાયેલો જૂનો સ્ટોક', 'पुराना बिना बिका स्टॉक'),
  'Estimated expiry loss': (
    'એક્સપાયરીનું અંદાજિત નુકસાન',
    'एक्सपायरी से अनुमानित नुकसान',
  ),
  'Turnover': ('ટર્નઓવર', 'टर्नओवर'),
  'Seven-day demand estimate': (
    'સાત દિવસની માંગનો અંદાજ',
    'सात दिन की अनुमानित माँग',
  ),
  'Uses 28 complete days. Estimates require 14 store selling days and 7 selling days for the product.': (
    '૨૮ પૂર્ણ દિવસ વપરાય છે. અંદાજ માટે દુકાનમાં વેચાણના ૧૪ દિવસ અને વસ્તુના ૭ દિવસ જોઈએ.',
    '२८ पूरे दिन इस्तेमाल होते हैं। अनुमान के लिए दुकान के १४ और उत्पाद के ७ बिक्री दिवस चाहिए।',
  ),
  'Insufficient sales history': (
    'વેચાણનો પૂરતો ઇતિહાસ નથી',
    'बिक्री का पर्याप्त इतिहास उपलब्ध नहीं है',
  ),
  'Expected units': ('અપેક્ષિત એકમો', 'अनुमानित इकाइयाँ'),
  'Suggested purchase': ('સૂચવેલી ખરીદી', 'सुझाई गई खरीद'),
  'Customer segments · 90 days': (
    'ગ્રાહક સમૂહો · ૯૦ દિવસ',
    'ग्राहक समूह · ९० दिन',
  ),
  'Groups use recency, order count and amounts paid. The report shows counts only.': (
    'સમૂહો છેલ્લો ઓર્ડર, ઓર્ડરની સંખ્યા અને ચૂકવેલી રકમથી બને છે. ફક્ત સંખ્યા દર્શાવાય છે.',
    'समूह हाल के ऑर्डर, ऑर्डर संख्या और भुगतान राशि से बनते हैं। रिपोर्ट में सिर्फ संख्या दिखती है।',
  ),
  'At risk': ('લાંબા સમયથી ગયા ગ્રાહકો', 'काफ़ी समय से खरीदारी न करने वाले'),
  'High spend': ('વધુ ખર્ચ કરનારા', 'ज़्यादा खर्च करने वाले'),
  'Repeat buyers': ('ફરી ખરીદનાર', 'दोबारा खरीदने वाले'),
  'Recent buyers': ('તાજેતરના ખરીદનાર', 'हाल के खरीदार'),
  'Frequently bought together': (
    'ઘણી વાર સાથે ખરીદાતા ઉત્પાદનો',
    'अक्सर साथ खरीदे जाने वाले उत्पाद',
  ),
  'A pair must appear together in at least three completed paid orders.': (
    'જોડી ઓછામાં ઓછા ત્રણ પૂર્ણ ચૂકવાયેલા ઓર્ડરમાં સાથે હોવી જોઈએ.',
    'जोड़ी कम से कम तीन भुगतान किए गए पूर्ण ऑर्डर में साथ होनी चाहिए।',
  ),
  'No activity in this period.': (
    'આ સમયગાળામાં કોઈ પ્રવૃત્તિ નથી.',
    'इस अवधि में कोई गतिविधि नहीं है।',
  ),
  'The CSV contains more rows.': (
    'CSVમાં વધુ પંક્તિઓ છે.',
    'CSV में और पंक्तियाँ हैं।',
  ),
  'Unavailable': ('ઉપલબ્ધ નથી', 'अनुपलब्ध'),
  'Retry': ('ફરી પ્રયાસ કરો', 'फिर कोशिश करें'),
  'Cancel': ('રદ કરો', 'रद्द करें'),
  'Save': ('સાચવો', 'सहेजें'),
  'orders': ('ઓર્ડર', 'ऑर्डर'),
  'units': ('એકમો', 'इकाइयाँ'),
  'available': ('ઉપલબ્ધ', 'उपलब्ध'),
  'expired': ('એક્સપાયર થયેલાં', 'एक्सपायर्ड'),
  'margin': ('નફો', 'लाभ'),
  'Daily shop summary': ('દુકાનનો દૈનિક સારાંશ', 'दुकान का दैनिक सारांश'),
  'Surat time': ('સુરતનો સમય', 'सूरत का समय'),
  'Today’s totals are still in progress.': (
    'આજના કુલ આંકડા હજુ બદલાઈ રહ્યાં છે.',
    'आज के कुल आँकड़े अभी बदल रहे हैं।',
  ),
  'Yesterday': ('ગઈકાલ', 'कल'),
  'Edit daily goals': ('દૈનિક લક્ષ્યો બદલો', 'दैनिक लक्ष्य बदलें'),
  'Refresh summary': ('સારાંશ તાજો કરો', 'सारांश ताज़ा करें'),
  'Could not load the daily summary.': (
    'દૈનિક સારાંશ લોડ થઈ શક્યો નથી.',
    'दैनिक सारांश लोड नहीं हो सका।',
  ),
  'Recorded results': ('નોંધાયેલાં પરિણામો', 'दर्ज परिणाम'),
  'Completed sales': ('પૂર્ણ થયેલાં વેચાણ', 'पूरी हुई बिक्री'),
  'Gross margin after refunds': (
    'રિફંડ પછીનો કુલ નફો',
    'रिफ़ंड के बाद सकल मार्जिन',
  ),
  'Unavailable without positive net merchandise sales': (
    'ચોખ્ખું વસ્તુ વેચાણ હકારાત્મક હોય ત્યારે ઉપલબ્ધ છે',
    'धनात्मक शुद्ध वस्तु बिक्री होने पर उपलब्ध है',
  ),
  'Revenue goal': ('આવકનું લક્ષ્ય', 'राजस्व लक्ष्य'),
  'Revenue remaining': ('લક્ષ્ય માટે બાકી આવક', 'लक्ष्य तक शेष राजस्व'),
  'Gross margin goal': ('કુલ નફાનું લક્ષ્ય', 'सकल मार्जिन लक्ष्य'),
  'Gross margin is below goal. Review product costs and discounts.': (
    'કુલ નફો લક્ષ્યથી ઓછો છે. વસ્તુની કિંમત અને છૂટ તપાસો.',
    'सकल मार्जिन लक्ष्य से कम है। वस्तु की लागत और छूट की समीक्षा करें।',
  ),
  'Set a revenue or margin goal for this day.': (
    'આ દિવસ માટે આવક અથવા નફાનું લક્ષ્ય નક્કી કરો.',
    'इस दिन के लिए राजस्व या मार्जिन लक्ष्य तय करें।',
  ),
  'Shop actions': ('દુકાનનાં કાર્યો', 'दुकान के काम'),
  'Stock and open orders reflect the current shop.': (
    'જથ્થો અને બાકી ઓર્ડર દુકાનની હાલની સ્થિતિ દર્શાવે છે.',
    'स्टॉक और खुले ऑर्डर दुकान की मौजूदा स्थिति दिखाते हैं।',
  ),
  'Orders to review in Fulfilment': (
    'ઓર્ડર પ્રક્રિયામાં તપાસવાના ઓર્ડર',
    'पूर्ति अनुभाग में समीक्षा के लिए ऑर्डर',
  ),
  'Low-stock products to review in Inventory': (
    'સ્ટોક વિભાગમાં તપાસવા જેવી ઓછી જથ્થાવાળી વસ્તુઓ',
    'स्टॉक अनुभाग में जाँच के लिए कम स्टॉक वाले उत्पाद',
  ),
  'Products with units expiring within seven days': (
    'સાત દિવસમાં મુદત પૂરી થતો જથ્થો ધરાવતી વસ્તુઓ',
    'सात दिन में एक्सपायर होने वाला स्टॉक रखने वाले उत्पाद',
  ),
  'Products with older stock and no sales in 30 days': (
    'જૂનો જથ્થો ધરાવતી અને ૩૦ દિવસથી ન વેચાયેલી વસ્તુઓ',
    'पुराने स्टॉक वाले उत्पाद जिनकी 30 दिन से बिक्री नहीं हुई',
  ),
  'Deliveries missing a recorded cost': (
    'ખર્ચ નોંધાયો નથી એવી ડિલિવરીઓ',
    'वे डिलीवरी जिनकी लागत दर्ज नहीं है',
  ),
  'There are no alerts in these checks.': (
    'આ તપાસોમાં કોઈ ચેતવણી નથી.',
    'इन जाँचों में कोई चेतावनी नहीं है।',
  ),
  'Leave a goal blank to clear it.': (
    'લક્ષ્ય કાઢવા માટે તેને ખાલી રાખો.',
    'लक्ष्य हटाने के लिए उसे खाली छोड़ें।',
  ),
  'Revenue goal in rupees': (
    'રૂપિયામાં આવકનું લક્ષ્ય',
    'रुपये में राजस्व लक्ष्य',
  ),
  'Gross margin goal (%)': ('કુલ નફાનું લક્ષ્ય (%)', 'सकल मार्जिन लक्ष्य (%)'),
  'Enter a percentage from 0 to 100.': (
    '૦ થી ૧૦૦ સુધીની ટકાવારી દાખલ કરો.',
    '0 से 100 के बीच प्रतिशत दर्ज करें।',
  ),
  'expiring in seven days': (
    'એકમોની મુદત સાત દિવસમાં પૂરી થશે',
    'इकाइयाँ सात दिन में एक्सपायर होंगी',
  ),
  'Uses 28 complete days. Suggested purchases exclude stock expiring within seven days. Check open supplier orders before purchasing.': (
    '૨૮ પૂર્ણ દિવસ વપરાય છે. સૂચવેલી ખરીદીમાં સાત દિવસમાં મુદત પૂરી થતો જથ્થો ઉપયોગી ગણાતો નથી. ખરીદતા પહેલાં બાકી સપ્લાયર ઓર્ડર તપાસો.',
    '28 पूरे दिन इस्तेमाल होते हैं। सुझाई गई खरीद में सात दिन में एक्सपायर होने वाले स्टॉक को उपयोगी नहीं माना जाता। खरीद से पहले बाकी आपूर्तिकर्ता ऑर्डर देखें।',
  ),
  'Internal management report': (
    'આંતરિક વ્યવસ્થાપન અહેવાલ',
    'आंतरिक प्रबंधन रिपोर्ट',
  ),
  'Period': ('સમયગાળો', 'अवधि'),
};
