import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/main.dart';

void main() {
  testWidgets('renders the contract-first foundation', (tester) async {
    await tester.pumpWidget(const SymplyBudgetApp());

    expect(find.text('Symply Budget'), findsOneWidget);
    expect(find.text('Contract first. Offline first.'), findsOneWidget);
    expect(find.textContaining('37 requirements'), findsOneWidget);
  });
}
