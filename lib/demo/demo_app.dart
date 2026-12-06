import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../budget_ui/budget_home.dart';
import '../domain/budget.dart';
import '../domain/budget_controller.dart';
import '../ui_kit/appearance.dart';
import 'demo_seed.dart';

/// A fresh demo ledger in memory: a local guest (no network sign-in) on the
/// "Ocean Park Household", seeded like the RN demo (AC-DEMO-01). Nothing is
/// persisted, so every launch starts again from the seed (RN flag.ts).
Future<BudgetController> openBudgetDemoLedger({
  DateTime Function()? now,
}) async {
  final clock = now ?? DateTime.now;
  final deviceId = newEntityId();
  final memberId = newEntityId();
  final settings = BudgetOp(
    opId: newEntityId(),
    hlc: HlcClock(deviceId).send(clock().millisecondsSinceEpoch).stamp,
    deviceId: deviceId,
    memberId: memberId,
    entity: EntityKind.settings,
    entityId: 'settings',
    action: OpAction.upsert,
    fields: {
      'name': budgetDemoHouseholdName,
      'currency': budgetDemoCurrency,
      'monthStartDay': 1,
    },
  );
  final controller = BudgetController(
    state: BudgetState.fold([settings]),
    deviceId: deviceId,
    memberId: memberId,
    persist: (_) async {},
    now: now,
  );
  await seedBudgetDemoLedger(controller);
  return controller;
}

/// The demo build's app: the signed-in Budget home with no relay, households,
/// backup or background sync wired, so nothing leaves the device.
class BudgetDemoApp extends StatelessWidget {
  const BudgetDemoApp({
    required this.controller,
    required this.appearance,
    super.key,
  });

  final BudgetController controller;
  final AppearanceController appearance;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: appearance,
    builder: (context, _) => MaterialApp(
      title: 'Symply Budget',
      theme: symplyTheme(Brightness.light),
      darkTheme: symplyTheme(Brightness.dark),
      themeMode: appearance.themeMode,
      home: BudgetHome(
        controller: controller,
        // A guest has no account to sign out of or lock.
        onLock: () {},
        appearance: appearance,
      ),
    ),
  );
}

Future<void> runBudgetDemo() async {
  final controller = await openBudgetDemoLedger();
  final appearance = AppearanceController();
  await appearance.load();
  runApp(BudgetDemoApp(controller: controller, appearance: appearance));
}
