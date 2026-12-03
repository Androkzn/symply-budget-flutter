import 'package:flutter_test/flutter_test.dart';
import 'package:symply_budget_flutter/main.dart';
import 'package:symply_budget_flutter/auth/auth.dart';

void main() {
  testWidgets('renders the contract-first foundation', (tester) async {
    await tester.pumpWidget(
      SymplyBudgetApp(controller: AuthController(DemoAuthRepository())),
    );

    expect(find.text('Symply Budget'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text('Create account'), findsOneWidget);
  });
}
