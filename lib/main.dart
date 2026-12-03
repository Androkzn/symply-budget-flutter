import 'package:material_ui/material_ui.dart';

import 'auth/auth.dart';
import 'auth/auth_page.dart';

void main() =>
    runApp(SymplyBudgetApp(controller: AuthController(DemoAuthRepository())));

class SymplyBudgetApp extends StatelessWidget {
  const SymplyBudgetApp({required this.controller, super.key});

  final AuthController controller;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Symply Budget',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1F766C)),
      useMaterial3: true,
    ),
    home: AuthBoundary(controller: controller),
  );
}

class AuthBoundary extends StatelessWidget {
  const AuthBoundary({required this.controller, super.key});

  final AuthController controller;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => switch (controller.status) {
      AuthStatus.signedIn => BudgetFoundationPage(controller: controller),
      _ => AuthPage(controller: controller),
    },
  );
}

class BudgetFoundationPage extends StatelessWidget {
  const BudgetFoundationPage({required this.controller, super.key});

  final AuthController controller;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Symply Budget')),
    body: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text(
          'Flutter implementation',
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: 8),
        Text(
          'Contract first. Offline first.',
          style: Theme.of(context).textTheme.headlineMedium,
        ),
        const SizedBox(height: 16),
        const Text(
          'This project starts from the shared Symply Budget requirements, acceptance cases and API contracts. Financial state will remain usable offline and native-only gates will require real device evidence.',
        ),
        const SizedBox(height: 24),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Baseline', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 12),
                const Text(
                  '37 requirements · 29 acceptance cases · 25 API operations',
                ),
                const SizedBox(height: 8),
                const Text(
                  'Next gate: local encrypted ledger + restart journey',
                ),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: controller.signOut,
                  child: const Text('Sign out'),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
