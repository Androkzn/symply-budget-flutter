import 'package:material_ui/material_ui.dart';

void main() => runApp(const SymplyBudgetApp());

class SymplyBudgetApp extends StatelessWidget {
  const SymplyBudgetApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Symply Budget',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1F766C)),
      useMaterial3: true,
    ),
    home: const BudgetFoundationPage(),
  );
}

class BudgetFoundationPage extends StatelessWidget {
  const BudgetFoundationPage({super.key});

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
              ],
            ),
          ),
        ),
      ],
    ),
  );
}
