import 'package:material_ui/material_ui.dart';

import 'auth.dart';

class OnboardingWelcomePage extends StatelessWidget {
  const OnboardingWelcomePage({
    required this.controller,
    this.onContinue,
    this.busy = false,
    this.error,
    super.key,
  });

  final AuthController controller;
  final VoidCallback? onContinue;
  final bool busy;
  final String? error;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            'Welcome to Symply Budget',
            style: Theme.of(context).textTheme.headlineMedium,
          ),
          const SizedBox(height: 12),
          const Text(
            'Take control of your money. Track spending, plan budgets, and reach your goals — on your own or with your household.',
          ),
          const SizedBox(height: 24),
          const _Benefit(
            title: 'Track Spending',
            detail: 'See where your money goes',
          ),
          const _Benefit(
            title: 'Plan Budgets',
            detail: 'Set limits and stay on track',
          ),
          const _Benefit(
            title: 'Share With Household',
            detail: 'Budget together, transparently',
          ),
          const SizedBox(height: 16),
          if (onContinue != null)
            FilledButton(
              onPressed: busy ? null : onContinue,
              child: Text(busy ? 'Please wait…' : 'Continue'),
            ),
          if (error case final message?)
            Semantics(liveRegion: true, child: Text(message)),
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: controller.signOut,
            child: const Text('Sign out'),
          ),
        ],
      ),
    ),
  );
}

class _Benefit extends StatelessWidget {
  const _Benefit({required this.title, required this.detail});

  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.check_circle_outline),
    title: Text(title),
    subtitle: Text(detail),
  );
}
