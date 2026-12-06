/// The portfolio demo ledger (AC-DEMO-01): the same believable year the RN demo
/// opens on, written through the controller's own feature actions — real rows
/// a visitor can edit or delete like any member's.
///
/// Port of RN e112797 src/features/budget/local/demoSeed.ts. Dates are relative
/// to the controller's clock ([BudgetController.today]), so a fixed clock gives
/// a fixed ledger. Differences from RN (no device store for them here): loan
/// schedules on the Loans & Debt payments, the mortgage record and wish cover
/// images are not written (docs/acceptance-matrix.md AC-DEMO-01).
library;

import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../pension/pension_actions.dart';
import '../planning/planning_actions.dart';
import '../savings/savings_actions.dart';
import '../wishes/wish_actions.dart';

/// `--dart-define=SYMPLY_BUDGET_DEMO_LEDGER=1` (RN EXPO_PUBLIC_BUDGET_DEMO_LEDGER,
/// flag.ts): a local guest on a fresh in-memory ledger, seeded on each launch.
const budgetDemoLedgerEnabled =
    String.fromEnvironment('SYMPLY_BUDGET_DEMO_LEDGER') == '1';

/// demoSeed.ts:37.
const budgetDemoHouseholdName = 'Ocean Park Household';
const budgetDemoCurrency = 'CAD';

/// RN LOCAL_SEED_CATEGORIES (packages/contracts/src/budget-categories.ts,
/// `localOrder`), the categories every RN local household is minted with.
const budgetDemoCategories = [
  'Groceries', 'Household Supplies', 'Restaurants & Takeout', //
  'Coffee & Snacks', 'Alcohol & Bars', 'Shopping', 'Rent & Mortgage',
  'HOA & Condo Fees', 'Utilities', 'Phone & Internet', 'Home Services',
  'Home Improvement', 'Furniture & Decor', 'Transportation', 'Car Payment',
  'Gas & Fuel', 'Public Transit', 'Rideshare & Taxi', 'Car Maintenance',
  'Parking', 'Travel & Vacation', 'Health & Fitness', 'Medical & Pharmacy',
  'Dental & Vision', 'Personal Care', 'Beauty', 'Clothing', 'Entertainment',
  'Hobbies', 'Gaming', 'Books & Music', 'Sports & Outdoors', 'Subscriptions',
  'Electronics & Tech', 'Home Office', 'Work Expenses', 'Education',
  'Childcare & Kids', "Kids' Activities", 'Baby & Family', 'Pets', 'Gifts',
  'Holidays & Seasonal', 'Charity & Donations', 'Family Support', 'Insurance',
  'Taxes', 'Government & Licenses', 'Fees', 'Cash & ATM',
  'Legal & Professional', 'Debt Payments', 'Savings & Investments', 'Income',
  'Other',
];

/// demoSeed.ts:43 — spending plan per seeded month, in cents.
const _monthlyBudgetCents = 240000;

typedef _Expense = ({
  String title,
  String vendor,
  String category,
  int cents,
  int day,
});

_Expense _e(String title, String vendor, String category, int cents, int day) =>
    (title: title, vendor: vendor, category: category, cents: cents, day: day);

/// demoSeed.ts:62-80.
final _thisMonth = [
  _e('Weekly shop', 'Save-On-Foods', 'Groceries', 14260, 3),
  _e('Flat white', 'Kafka’s', 'Coffee & Snacks', 625, 4),
  _e('Fill-up', 'Chevron', 'Gas & Fuel', 7840, 5),
  _e('Thai takeout', 'Sabai Thai', 'Restaurants & Takeout', 4720, 6),
  _e('Produce run', 'Granville Market', 'Groceries', 5385, 9),
  _e('Cold brew + pastry', 'Nemesis', 'Coffee & Snacks', 1150, 10),
  _e('Dog food', 'Bosley’s', 'Pets', 8999, 12),
  _e('Compass top-up', 'TransLink', 'Transportation', 5000, 13),
  _e('Big shop', 'Costco', 'Groceries', 21845, 14),
  _e('Dinner out', 'Published on Main', 'Restaurants & Takeout', 13600, 16),
  _e('Hydro', 'BC Hydro', 'Utilities', 9420, 17),
  _e('Coffee beans', '49th Parallel', 'Coffee & Snacks', 2200, 18),
  _e('Cinema', 'Cineplex', 'Entertainment', 3600, 19),
  _e('Weekly shop', 'Save-On-Foods', 'Groceries', 16730, 21),
  _e('Rain jacket', 'MEC', 'Clothing', 18900, 22),
  _e('Lunch with Sam', 'Miku', 'Restaurants & Takeout', 8450, 24),
  _e('Prescription', 'Shoppers', 'Medical & Pharmacy', 3175, 25),
];

/// demoSeed.ts:90-100.
final _lastMonth = [
  _e('Weekly shop', 'Save-On-Foods', 'Groceries', 18990, 3),
  _e('Hydro', 'BC Hydro', 'Utilities', 10180, 6),
  _e('Pizza night', 'Via Tevere', 'Restaurants & Takeout', 9240, 8),
  _e('Big shop', 'Costco', 'Groceries', 20415, 11),
  _e('Fill-up', 'Chevron', 'Gas & Fuel', 8120, 14),
  _e('Weekend in Tofino', 'Pacific Sands', 'Travel & Vacation', 42800, 19),
  _e('Weekly shop', 'Save-On-Foods', 'Groceries', 17650, 22),
  _e('Shelving', 'Home Depot', 'Furniture & Decor', 11245, 25),
  _e('Coffee beans', '49th Parallel', 'Coffee & Snacks', 1875, 27),
];

/// demoSeed.ts:108-119.
final _recurringMonth = [
  _e('Weekly shop', 'Save-On-Foods', 'Groceries', 15840, 4),
  _e('Fill-up', 'Chevron', 'Gas & Fuel', 7620, 6),
  _e('Flat white', 'Kafka’s', 'Coffee & Snacks', 625, 9),
  _e('Big shop', 'Costco', 'Groceries', 21390, 11),
  _e('Sushi takeout', 'Miku', 'Restaurants & Takeout', 6480, 13),
  _e('Weekly shop', 'Save-On-Foods', 'Groceries', 16470, 18),
  _e('Fill-up', 'Chevron', 'Gas & Fuel', 7980, 20),
  _e('Coffee beans', '49th Parallel', 'Coffee & Snacks', 2200, 21),
  _e('Dinner out', 'Published on Main', 'Restaurants & Takeout', 11250, 23),
  _e('Produce run', 'Granville Market', 'Groceries', 5960, 26),
];

/// demoSeed.ts:122-124 (index 0 = January).
const _hydroByMonth = [
  14200,
  13100,
  11800,
  9800,
  8400,
  7600,
  7200,
  7400,
  8100,
  9400,
  11900,
  13800,
];

/// demoSeed.ts:127-161 (1 = January).
final _seasonal = <int, List<_Expense>>{
  1: [
    _e('Ski pass', 'Cypress Mountain', 'Sports & Outdoors', 42000, 7),
    _e('Burst pipe repair', 'Mr. Rooter', 'Home Services', 390000, 19),
  ],
  2: [
    _e('Valentine’s dinner', 'Hawksworth', 'Restaurants & Takeout', 18600, 14),
  ],
  3: [_e('Spring service', 'Kal Tire', 'Car Maintenance', 38900, 17)],
  4: [
    _e('Tax return prep', 'H&R Block', 'Legal & Professional', 25000, 12),
    _e('Soil + seedlings', 'GardenWorks', 'Hobbies', 12400, 19),
  ],
  5: [
    _e('Mother’s Day gift', 'Indigo', 'Gifts', 8500, 9),
    _e('Bike tune-up', 'Obsession Bikes', 'Sports & Outdoors', 9500, 16),
  ],
  6: [_e('Concert tickets', 'Ticketmaster', 'Entertainment', 22000, 10)],
  7: [
    _e('Okanagan trip', 'Airbnb', 'Travel & Vacation', 128000, 5),
    _e('Winery tour', 'Mission Hill', 'Alcohol & Bars', 9800, 7),
    _e('Transmission repair', 'Kal Tire', 'Car Maintenance', 330000, 16),
  ],
  8: [
    _e('Back-to-school course', 'Langara', 'Education', 14500, 20),
    _e('Camping gear', 'MEC', 'Sports & Outdoors', 23000, 24),
  ],
  9: [_e('Rain jacket', 'MEC', 'Clothing', 18900, 22)],
  10: [_e('Halloween', 'Party City', 'Holidays & Seasonal', 6500, 28)],
  11: [_e('Winter boots', 'Sporting Life', 'Clothing', 21000, 14)],
  12: [
    _e('Holiday gifts', 'Various', 'Gifts', 64000, 12),
    _e('Tree + decorations', 'Home Depot', 'Holidays & Seasonal', 9000, 6),
  ],
};

/// demoSeed.ts:167-168.
const _everydayFactor = [
  1.08,
  0.9,
  0.96,
  1.04,
  0.93,
  1.12,
  1.18,
  1.0,
  1.0,
  1.05,
  0.97,
  1.22,
];
const _everydayCategories = {
  'Groceries',
  'Gas & Fuel',
  'Restaurants & Takeout',
  'Coffee & Snacks',
};

/// demoSeed.ts:171-184.
final _occasional = [
  _e('Haircut', 'Barber & Co', 'Personal Care', 4500, 10),
  _e('Vet check-up', 'Kitsilano Vet', 'Pets', 12800, 14),
  _e('Two novels', 'Kidsbooks', 'Books & Music', 3900, 12),
  _e('Headphones', 'Best Buy', 'Electronics & Tech', 17900, 19),
  _e('Allergy meds', 'Shoppers', 'Medical & Pharmacy', 2650, 8),
  _e('Downtown parking', 'EasyPark', 'Parking', 2400, 16),
  _e('Yoga class pack', 'YYoga', 'Health & Fitness', 9000, 3),
  _e(
    'Food bank donation',
    'Greater Vancouver Food Bank',
    'Charity & Donations',
    5000,
    24,
  ),
  _e('Board game', 'Drexoll Games', 'Gaming', 6500, 21),
  _e('Desk lamp', 'IKEA', 'Home Office', 4900, 27),
  _e('Birthday gift', 'Etsy', 'Gifts', 7500, 18),
  _e('Dog grooming', 'Bosley’s', 'Pets', 8500, 25),
];

/// JS `Math.round` (half up, also for the .5 cases the factor produces).
int _jsRound(double value) => (value + 0.5).floor();

/// demoSeed.ts:190-212.
List<_Expense> _generatedMonth(int month) {
  final factor = _everydayFactor[month - 1];
  return [
    for (final row in _recurringMonth)
      _everydayCategories.contains(row.category)
          ? _e(
              row.title,
              row.vendor,
              row.category,
              _jsRound(row.cents * factor / 5) * 5,
              row.day,
            )
          : row,
    _occasional[(month * 5) % _occasional.length],
    _occasional[(month * 5 + 7) % _occasional.length],
    _e('Hydro', 'BC Hydro', 'Utilities', _hydroByMonth[month - 1], 17),
    ...?_seasonal[month],
  ];
}

typedef _Income = ({String label, String source, int cents, int day});

/// demoSeed.ts:226-244.
List<_Income> _incomeFor(int month) {
  final paycheque = month >= 5 ? 274000 : 262000;
  const extras = <int, _Income>{
    2: (label: 'Logo design gig', source: 'freelance', cents: 85000, day: 22),
    3: (label: 'Annual bonus', source: 'bonus', cents: 350000, day: 15),
    4: (label: 'CRA tax refund', source: 'tax_refund', cents: 128000, day: 26),
    5: (label: 'Website build', source: 'freelance', cents: 120000, day: 24),
    6: (
      label: 'Sold old bike',
      source: 'marketplace_sale',
      cents: 32000,
      day: 9,
    ),
    8: (
      label: 'Consulting session',
      source: 'freelance',
      cents: 64000,
      day: 18,
    ),
    9: (label: 'Returned rain boots', source: 'refund', cents: 11900, day: 23),
    12: (label: 'Holiday gift', source: 'gift', cents: 30000, day: 20),
  };
  return [
    (label: 'Paycheque', source: 'payroll', cents: paycheque, day: 1),
    (label: 'Paycheque', source: 'payroll', cents: paycheque, day: 15),
    (label: 'Paycheque — Sam', source: 'payroll', cents: 198000, day: 20),
    ?extras[month],
  ];
}

/// demoSeed.ts:269-273.
const _caps = {
  'Groceries': 70000,
  'Restaurants & Takeout': 25000,
  'Coffee & Snacks': 6000,
};

/// demoSeed.ts:288-319.
const _planned = [
  (
    title: 'Winter tyres',
    description: 'Swap before the first freeze. Quoted at Kal Tire.',
    category: 'Car Maintenance',
    min: 90000,
    max: 120000,
    priority: 'high',
    offset: 0,
    day: 27,
  ),
  (
    title: 'Dentist — two cleanings',
    description: 'Both of us, before the benefit year resets.',
    category: 'Medical & Pharmacy',
    min: 32000,
    max: 40000,
    priority: 'medium',
    offset: 0,
    day: 20,
  ),
  (
    title: 'Replace the laptop',
    description: 'The old one will not hold a charge through a meeting.',
    category: 'Electronics & Tech',
    min: 180000,
    max: 220000,
    priority: 'medium',
    offset: 1,
    day: 12,
  ),
];

typedef _Recurring = ({
  String label,
  String group,
  String category,
  int cents,
  int day,
  List<int>? months,
});

_Recurring _r(
  String label,
  String group,
  String category,
  int cents,
  int day, [
  List<int>? months,
]) => (
  label: label,
  group: group,
  category: category,
  cents: cents,
  day: day,
  months: months,
);

/// demoSeed.ts:519-547. The Loans & Debt rows' 0% instalment plans
/// (`loan`) have no Flutter store and are not written.
final _recurring = [
  _r('Mortgage — Ocean Park condo', 'Housing', 'Rent & Mortgage', 165000, 1),
  _r('Strata fees', 'Housing', 'HOA & Condo Fees', 48500, 1),
  _r('Life insurance — Alex', 'Insurance', 'Insurance', 11800, 5),
  _r('Home & contents insurance', 'Insurance', 'Insurance', 9600, 5),
  _r('Pet insurance', 'Insurance', 'Pets', 6400, 7),
  _r('ICBC car insurance', 'Insurance', 'Insurance', 14200, 15),
  _r('Life insurance — Sam', 'Insurance', 'Insurance', 5200, 5),
  _r('AppleCare+', 'Loans & Debt', 'Electronics & Tech', 1200, 12),
  _r('Fridge — Rona', 'Loans & Debt', 'Home Improvement', 17600, 18),
  _r('Sam’s iPhone', 'Loans & Debt', 'Electronics & Tech', 9400, 12),
  _r('Sofa — IKEA', 'Loans & Debt', 'Furniture & Decor', 8800, 20),
  _r('Tires — Canadian Tire', 'Loans & Debt', 'Car Maintenance', 2700, 25),
  _r('Gym membership', 'Subscriptions', 'Health & Fitness', 6500, 8),
  _r('Adobe Creative Cloud', 'Subscriptions', 'Subscriptions', 13900, 14, [3]),
  _r('Streaming bundle', 'Subscriptions', 'Subscriptions', 2299, 2),
  _r('ChatGPT Plus', 'Subscriptions', 'Subscriptions', 2900, 9),
  _r('Spotify Duo', 'Subscriptions', 'Subscriptions', 1699, 22),
  _r('iCloud+ 200 GB', 'Subscriptions', 'Subscriptions', 399, 3),
  _r('Phone — Alex', 'Utilities', 'Phone & Internet', 2500, 2),
  _r('Phone — Sam', 'Utilities', 'Phone & Internet', 2500, 2),
  _r('Internet — Telus', 'Utilities', 'Phone & Internet', 8500, 2),
  _r('Massage therapy', 'Health', 'Health & Fitness', 8500, 16, [
    2,
    4,
    6,
    8,
    10,
  ]),
];

/// demoSeed.ts:664-697. Covers are RN web-build assets, not written here.
const _wishes = [
  (
    title: 'Sailboat for Howe Sound',
    notes:
        'A trailerable 26-footer: weekends on the water without marina fees.',
    cents: 4500000,
    target: '2029-06-01',
    entries: [
      'Take the ASA 101 course at Jericho first.',
      'Used MacGregor 26s go for \$35–45k on the Island.',
    ],
    achieved: false,
  ),
  (
    title: 'Overland camper truck',
    notes: 'Six months driving the Rockies, the Yukon and down to Baja.',
    cents: 38000000,
    target: '2032-05-01',
    entries: ['Could rent one for two weeks first to be sure.'],
    achieved: false,
  ),
  (
    title: 'Kitchen remodel',
    notes:
        'Open the wall to the dining room, quartz counters, induction range.',
    cents: 3500000,
    target: '2027-09-01',
    entries: <String>[],
    achieved: false,
  ),
  (
    title: 'Espresso machine',
    notes: 'Bought on Boxing Day sale.',
    cents: 120000,
    target: '2025-12-26',
    entries: <String>[],
    achieved: true,
  ),
];

/// Fills [controller]'s ledger with the RN demo year. Writes nothing to a
/// ledger that already holds a transaction (demoSeed.ts:393-401) and returns
/// whether it seeded.
Future<bool> seedBudgetDemoLedger(BudgetController controller) async {
  if (controller.view.transactions.isNotEmpty) return false;
  final today = DateTime.parse(controller.today);
  final todayYmd = controller.today;
  Money money(int cents) => Money(cents, currency: budgetDemoCurrency);

  ({int year, int month}) slot(int offset) {
    final target = DateTime(today.year, today.month + offset, 1);
    return (year: target.year, month: target.month);
  }

  String ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // demoSeed.ts:334-340: the day clamped to the month's length.
  String dateIn(int offset, int day) {
    final s = slot(offset);
    final last = DateTime(s.year, s.month + 1, 0).day;
    return ymd(DateTime(s.year, s.month, day < last ? day : last));
  }

  // demoSeed.ts:352-356: spending and income never dated after today.
  String spentDate(int offset, int day) {
    final dated = dateIn(offset, day);
    return dated.compareTo(todayYmd) > 0 ? todayYmd : dated;
  }

  // demoSeed.ts:250-253: January of this year up to now, at least two months.
  final oldest = -(today.month - 1) < -1 ? -(today.month - 1) : -1;
  final offsets = [for (var o = oldest; o <= 0; o++) o];

  // RN mints these with the household; a Flutter ledger starts without them.
  final groupId = controller.newId();
  final accountId = controller.newId();
  final categoryIds = <String, String>{
    for (final name in budgetDemoCategories) name: controller.newId(),
  };
  await controller.editBatch([
    (
      entity: EntityKind.account,
      id: accountId,
      fields: {
        'name': 'Chequing',
        'type': 'chequing',
        'openingBalance': money(0).toJson(),
        'archived': false,
      },
      delete: false,
    ),
    (
      entity: EntityKind.categoryGroup,
      id: groupId,
      fields: {'name': 'Categories', 'order': 0},
      delete: false,
    ),
    for (final (i, name) in budgetDemoCategories.indexed)
      (
        entity: EntityKind.category,
        id: categoryIds[name]!,
        fields: {
          'name': name,
          'groupId': groupId,
          'order': i,
          'archived': false,
        },
        delete: false,
      ),
  ]);

  // Vendor is the payee, as a receipt writes it (receipt_session.dart); the
  // RN title is the note.
  List<_Expense> expensesFor(int offset) => switch (offset) {
    0 => _thisMonth,
    -1 => _lastMonth,
    _ => _generatedMonth(slot(offset).month),
  };
  await controller.editBatch([
    for (final offset in offsets)
      for (final row in expensesFor(offset))
        (
          entity: EntityKind.transaction,
          id: controller.newId(),
          fields: {
            'kind': 'expense',
            'amount': money(row.cents).toJson(),
            'date': spentDate(offset, row.day),
            'accountId': accountId,
            'categoryId': categoryIds[row.category]!,
            'payee': row.vendor,
            'note': row.title,
          },
          delete: false,
        ),
  ]);

  for (final offset in offsets) {
    for (final income in _incomeFor(slot(offset).month)) {
      await controller.addSavingsIncome(
        sourceType: income.source,
        label: income.label,
        amount: money(income.cents),
        date: spentDate(offset, income.day),
      );
    }
  }

  for (final offset in offsets) {
    final s = slot(offset);
    await controller.setMonthCap(
      '${s.year}-${s.month.toString().padLeft(2, '0')}',
      money(_monthlyBudgetCents),
    );
  }

  final cappedYears = {for (final o in offsets) slot(o).year};
  for (final MapEntry(key: category, value: cents) in _caps.entries) {
    for (final year in cappedYears) {
      await controller.upsertSubBudget(
        categoryId: categoryIds[category]!,
        year: year,
        limitType: 'amount',
        amount: money(cents),
      );
    }
  }

  for (final item in _planned) {
    await controller.addPlannedItem(
      title: item.title,
      description: item.description,
      categoryId: categoryIds[item.category],
      priority: item.priority,
      estimatedMin: money(item.min),
      estimatedMax: money(item.max),
      targetDate: dateIn(item.offset, item.day),
      today: todayYmd,
    );
  }

  for (final row in _recurring) {
    await controller.addRecurringPayment(
      label: row.label,
      amount: money(row.cents),
      dayOfMonth: row.day,
      groupLabel: row.group,
      categoryId: categoryIds[row.category],
      isEssential: row.group != 'Subscriptions',
      customMonths: row.months != null,
      scopeYear: row.months == null ? null : today.year,
      activeMonths: row.months,
    );
  }
  final finished = [
    for (final o in offsets)
      if (o < 0) slot(o),
  ];
  if (finished.isNotEmpty) await controller.applyRecurringPayments(finished);

  final member = controller.memberId;
  await controller.setMemberLine(
    memberId: member,
    accountType: 'rrsp',
    room: money(1840000),
    goal: money(1200000),
  );
  await controller.setMemberLine(
    memberId: member,
    accountType: 'tfsa',
    room: money(2100000),
    goal: money(700000),
  );
  for (final offset in offsets) {
    await controller.addMemberContribution(
      memberId: member,
      accountType: 'rrsp',
      amount: money(50000),
      employerAmount: money(25000),
      date: spentDate(offset, 15),
    );
    await controller.addMemberContribution(
      memberId: member,
      accountType: 'tfsa',
      amount: money(30000),
      date: spentDate(offset, 1),
    );
  }

  for (final wish in _wishes) {
    final id = await controller.addWish(
      title: wish.title,
      notes: wish.notes,
      estimate: money(wish.cents),
      targetDate: wish.target,
    );
    for (final body in wish.entries) {
      await controller.addWishNote(id, body);
    }
    if (wish.achieved) await controller.completeWish(id);
  }
  return true;
}
