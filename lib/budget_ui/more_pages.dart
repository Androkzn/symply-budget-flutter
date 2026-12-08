part of 'budget_home.dart';

// The "More" hub, the gear's Settings, the avatar's Profile and the bell's
// Notifications, ported from the reference RN app (e112797). Only rows whose
// destination exists in this app are shown; every function the old toolbar
// and drawer reached has a row here (see the U2 notes for the RN file map).

Future<void> _push(BuildContext context, WidgetBuilder builder) =>
    Navigator.of(context).push<void>(MaterialPageRoute(builder: builder));

/// RN SettingsScreen.tsx:193-198 `handleSignOut`: a confirm alert ("Sign
/// out" / "Are you sure you want to sign out?" / Cancel / destructive "Sign
/// out") before [onLock] runs. Shared by the More row and the Profile
/// button, which both call `Alert.alert` the same way in RN.
Future<void> _confirmSignOut(BuildContext context, VoidCallback onLock) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      key: const ValueKey('sign-out-confirm-dialog'),
      title: const Text('Sign out'),
      content: const Text('Are you sure you want to sign out?'),
      actions: [
        TextButton(
          key: const ValueKey('sign-out-confirm-cancel'),
          onPressed: () => Navigator.of(dialog).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: const ValueKey('sign-out-confirm-ok'),
          onPressed: () => Navigator.of(dialog).pop(true),
          child: Text(
            'Sign out',
            style: TextStyle(color: SbTheme.of(dialog).errorText),
          ),
        ),
      ],
    ),
  );
  if (confirmed ?? false) onLock();
}

/// RN SettingsScreen.tsx:351-369 / ProfileQuickSignInCard.tsx: the Face ID /
/// biometrics row is a `Toggle` drawn inline in the row, not a drill-in
/// page. Absent (returns an empty widget) until the platform reports a
/// usable biometric, same as RN (`biometric.available`).
class _BiometricInlineRow extends StatefulWidget {
  const _BiometricInlineRow({
    required this.lock,
    required this.scope,
    this.rowKey = const ValueKey('settings-row-biometric'),
    this.toggleKey = const ValueKey('settings-toggle-biometric'),
  });

  final BiometricLockController lock;
  final String scope;

  /// Distinct per host screen. RN shares one testID (`settings-row-biometric`)
  /// between More and Profile for the same `ProfileQuickSignInCard`; this
  /// app's one-row-one-key test convention needs the two rows to differ, so
  /// Profile passes its own keys while [scope] (the saved setting) stays the
  /// same as More's — one toggle, two places to see and flip it.
  final Key rowKey;
  final Key toggleKey;

  @override
  State<_BiometricInlineRow> createState() => _BiometricInlineRowState();
}

class _BiometricInlineRowState extends State<_BiometricInlineRow> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.lock.probe());
    unawaited(widget.lock.load(widget.scope));
  }

  Future<void> _toggle(bool next) async {
    final lock = widget.lock;
    if (next) {
      final ok = await lock.enable(widget.scope);
      if (!ok && mounted) {
        await showDialog<void>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('Failed'),
            content: Text(lock.error ?? biometricFailureMessage),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(),
                child: const Text('OK'),
              ),
            ],
          ),
        );
      }
    } else {
      await lock.disable();
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.lock,
    builder: (context, _) {
      final lock = widget.lock;
      if (!lock.available) return const SizedBox.shrink();
      return SbSettingRow(
        key: widget.rowKey,
        icon: 'face-id',
        title: lock.typeName,
        subtitle: lock.enabled
            ? 'Enabled for quick sign in'
            : 'Enable for faster login',
        chevron: false,
        trailing: Switch(
          key: widget.toggleKey,
          value: lock.enabled,
          onChanged: lock.busy ? null : (next) => unawaited(_toggle(next)),
        ),
      );
    },
  );
}

/// RN AppVersionFooter.tsx: version, build and environment under the About
/// rows (More and Profile). `package_info_plus` reads the native bundle
/// (already a transitive dep via other plugins, pinned in pubspec.lock at
/// 10.2.2 — this just promotes it to a direct one, so no new resolution).
/// RN also prints the backend target and a build timestamp from its own
/// build pipeline (`ENV`, `app.config.ts`); neither exists on this side yet,
/// so only the version/build line is shown.
class _VersionFooter extends StatelessWidget {
  const _VersionFooter();

  @override
  Widget build(BuildContext context) => FutureBuilder<PackageInfo>(
    future: PackageInfo.fromPlatform(),
    builder: (context, snapshot) {
      final info = snapshot.data;
      if (info == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: SbSpace.md),
        child: Center(
          child: Text(
            'Symply Budget v${info.version} (Build ${info.buildNumber})',
            key: const ValueKey('settings-version-footer'),
            style: TextStyle(
              fontSize: 12,
              color: SbTheme.of(context).textSecondary,
            ),
          ),
        ),
      );
    },
  );
}

/// Body of a drill-in page: RN header with back button over a padded list.
class _DrillPage extends StatelessWidget {
  const _DrillPage({
    required this.title,
    required this.children,
    this.onSettings,
  });

  final String title;
  final List<Widget> children;
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        SbScreenHeader(
          title: title,
          onBack: () => Navigator.of(context).maybePop(),
          onSettings: onSettings,
        ),
        Expanded(
          // Short lists: built whole (not lazily) so every row exists.
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              SbSpace.base,
              SbSpace.base,
              SbSpace.base,
              SbMetrics.layoutBottomSafeArea,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    ),
  );
}

/// RN src/screens/main/SettingsScreen.tsx (the More tab) with
/// src/components/navigation/TabOverflowSection.tsx at the top, in RN order
/// (user reference more-1..4, 2026-12-06). Rows whose RN screen is not ported
/// yet open [_NotPortedPage], which says so.
class _MoreTab extends StatelessWidget {
  const _MoreTab({required this.home, required this.month});

  final BudgetHome home;
  final String month;

  @override
  Widget build(BuildContext context) {
    final c = home.controller;
    final busy = c.saving;
    final colors = SbTheme.of(context);
    VoidCallback? open(WidgetBuilder builder) =>
        busy ? null : () => unawaited(_push(context, builder));
    VoidCallback? later(String title, String rnSource) =>
        open((_) => _NotPortedPage(title: title, rnSource: rnSource));
    final year = int.parse(month.substring(0, 4));
    const gap = SizedBox(height: SbSpace.md);
    return SingleChildScrollView(
      key: const ValueKey('settings-screen'),
      padding: EdgeInsets.fromLTRB(
        SbSpace.base,
        SbSpace.base,
        SbSpace.base,
        sbTabBarInset(context),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // TabOverflowSection: brand.cjs tabs that are not pinned.
          const SbGroupLabel('More tabs'),
          SbSettingRow(
            key: const ValueKey('more-tab-pension'),
            icon: 'registered-account',
            title: 'Pension',
            onTap: open((_) => PensionPage(controller: c)),
          ),
          SbSettingRow(
            key: const ValueKey('more-tab-mortgage'),
            icon: 'housing',
            title: 'Mortgage',
            onTap: open((_) => MortgagePage(onLock: home.onLock)),
          ),
          SbSettingRow(
            key: const ValueKey('more-tab-wishes'),
            icon: 'goal',
            title: 'Wishes',
            onTap: open((_) => WishesPage(controller: c)),
          ),
          gap,
          const SbGroupLabel('Customization'),
          SbSettingRow(
            key: const ValueKey('more-customize-tabs'),
            icon: 'filter',
            title: 'Customize Tabs',
            onTap: later(
              'Customize Tabs',
              'src/screens/settings/TabCustomizationScreen.tsx',
            ),
          ),
          gap,
          // INSIGHTS: Budget's year-scale views.
          const SbGroupLabel('Insights'),
          SbSettingRow(
            key: const ValueKey('settings-row-budget-timeline'),
            icon: 'trends',
            title: 'Long-term plan',
            subtitle: '1–10 year timeline',
            onTap: open(
              (_) => PlanningPage(
                controller: c,
                initialMonth: month,
                initialTab: 3,
              ),
            ),
          ),
          SbSettingRow(
            key: const ValueKey('settings-row-budget-year-history'),
            icon: 'calendar',
            title: 'Previous years',
            subtitle: 'Import & monthly history',
            onTap: open((_) => SavingsHistoryPage(controller: c, year: year)),
          ),
          SbSettingRow(
            key: const ValueKey('settings-row-budget-compare-years'),
            icon: 'insights',
            title: 'Compare years',
            subtitle: 'Year-over-year',
            onTap: later(
              'Compare years',
              'src/screens/budget/savings/SavingsCompareYearsScreen.tsx',
            ),
          ),
          gap,
          const SbGroupLabel('Account'),
          if (home.householdsBuilder case final households?)
            SbSettingRow(
              key: const ValueKey('settings-row-household-members'),
              icon: 'home',
              title: 'Invite & Household',
              subtitle: 'Members, invites and households',
              onTap: open(households),
            ),
          if (home.biometricLock case final lock?)
            _BiometricInlineRow(lock: lock, scope: home.biometricScope!),
          gap,
          const SbGroupLabel('Preferences'),
          SbSettingRow(
            key: const ValueKey('settings-row-appearance'),
            icon: 'globe',
            title: 'Appearance',
            subtitle: 'Dark mode, theme settings',
            onTap: switch (home.appearance) {
              final appearance? => open(
                (_) => _DrillPage(
                  title: 'Appearance',
                  children: [AppearanceSettings(controller: appearance)],
                ),
              ),
              null => later(
                'Appearance',
                'src/screens/settings/AppearanceScreen.tsx',
              ),
            },
          ),
          SbSettingRow(
            key: const ValueKey('settings-row-currency'),
            icon: 'currency',
            title: 'Currency',
            subtitle: c.view.currency,
            onTap: later('Currency', 'src/screens/settings/CurrencyScreen.tsx'),
          ),
          SbSettingRow(
            key: const ValueKey('settings-row-region'),
            icon: 'location-pin',
            title: 'Region',
            subtitle: 'Set for accurate receipt sales tax',
            onTap: later('Region', 'src/screens/settings/RegionScreen.tsx'),
          ),
          gap,
          const SbGroupLabel('AI'),
          SbSettingRow(
            key: const ValueKey('settings-row-ai-providers'),
            icon: 'insights',
            title: 'Manage AI access',
            subtitle: 'Bring your own AI provider key',
            onTap: later('Manage AI access', 'app/ai-access/index.tsx'),
          ),
          gap,
          const SbGroupLabel('Notifications'),
          SbSettingRow(
            key: const ValueKey('settings-row-notification-settings'),
            icon: 'notifications',
            title: 'Notification Settings',
            subtitle: 'Manage push and email notifications',
            onTap: later(
              'Notification Settings',
              'src/screens/settings/NotificationSettingsScreen.tsx',
            ),
          ),
          gap,
          const SbGroupLabel('Data sharing'),
          SbSettingRow(
            key: const ValueKey('settings-row-data-sharing'),
            icon: 'share',
            title: 'Data sharing',
            subtitle: 'View or revoke Soft Transfer permissions',
            onTap: later('Data sharing', 'RN More → DATA SHARING'),
          ),
          gap,
          const SbGroupLabel('More Symply apps'),
          SbSettingRow(
            key: const ValueKey('settings-row-symply-apps'),
            icon: 'cube',
            title: 'Symply apps',
            subtitle: 'Install the rest of the family and share your profile',
            onTap: later('Symply apps', 'RN More → MORE SYMPLY APPS'),
          ),
          gap,
          const SbGroupLabel('Account'),
          SbSettingRow(
            key: const ValueKey('settings-row-sign-out'),
            icon: 'sign-out',
            title: 'Sign out',
            chevron: false,
            titleColor: colors.errorText,
            onTap: busy
                ? null
                : () => unawaited(_confirmSignOut(context, home.onLock)),
          ),
          gap,
          const SbGroupLabel('About'),
          SbSettingRow(
            key: const ValueKey('settings-row-terms'),
            icon: 'document-scan',
            title: 'Terms of Service',
            onTap: later(
              'Terms of Service',
              'src/screens/settings/TermsOfServiceScreen.tsx',
            ),
          ),
          SbSettingRow(
            key: const ValueKey('settings-row-privacy'),
            icon: 'privacy',
            title: 'Privacy Policy',
            onTap: later(
              'Privacy Policy',
              'src/screens/settings/PrivacyPolicyScreen.tsx',
            ),
          ),
          const _VersionFooter(),
        ],
      ),
    );
  }
}

/// A More row whose RN screen is not ported yet: the RN header and an honest
/// note instead of a dead tap.
class _NotPortedPage extends StatelessWidget {
  const _NotPortedPage({required this.title, required this.rnSource});

  final String title;
  final String rnSource;

  @override
  Widget build(BuildContext context) => _DrillPage(
    title: title,
    children: [
      SbCard(
        child: Text(
          '$title is not available in this version of Symply Budget yet.',
          key: ValueKey('not-ported-${title.toLowerCase()}'),
          style: TextStyle(color: SbTheme.of(context).textSecondary),
        ),
      ),
    ],
  );
}

/// RN src/screens/budget/BudgetSettingsScreen.tsx (the header gear, also the
/// screen the Planning tab's gear pushes — BudgetNavigator.tsx registers the
/// same `BudgetSettings` route on the stack whose root is the Planning tab):
/// MANAGE BUDGET. Monthly caps and sub-budgets live in the planning tools;
/// Budget Transfer has no Flutter screen yet. PREFERENCES / AI / NOTIFICATIONS
/// (Spending Categories, Appearance, Currency, Region, AI, Notification
/// Settings) are ported on the More tab instead (see `_MoreTab`) — not
/// duplicated here.
class _BudgetSettingsPage extends StatelessWidget {
  const _BudgetSettingsPage({required this.home, required this.month});

  final BudgetHome home;
  final String month;

  @override
  Widget build(BuildContext context) {
    final c = home.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        VoidCallback? planning(int tab) => c.saving
            ? null
            : () => unawaited(
                _push(
                  context,
                  (_) => PlanningPage(
                    controller: c,
                    initialMonth: month,
                    initialTab: tab,
                  ),
                ),
              );
        VoidCallback? later(String title, String rnSource) => c.saving
            ? null
            : () => unawaited(
                _push(
                  context,
                  (_) => _NotPortedPage(title: title, rnSource: rnSource),
                ),
              );
        return _DrillPage(
          title: 'Settings',
          children: [
            const SbGroupLabel('Manage budget'),
            SbSettingRow(
              key: const ValueKey('budget-settings-monthly-caps-link'),
              icon: 'calendar',
              title: 'Monthly Budget',
              subtitle: 'Set the budget for each month of the year',
              onTap: planning(1),
            ),
            SbSettingRow(
              key: const ValueKey('budget-settings-transfer-link'),
              icon: 'transfer',
              title: 'Budget Transfer',
              subtitle:
                  'Move leftover to next month, a savings goal, or '
                  'TFSA/RRSP',
              onTap: later(
                'Budget Transfer',
                'src/screens/budget/BudgetSettingsScreen.tsx (BudgetTransfer)',
              ),
            ),
            SbSettingRow(
              key: const ValueKey('budget-settings-sub-budgets-link'),
              icon: 'categories',
              title: 'Sub-budgets',
              subtitle: 'Cap categories by amount or % of the total',
              onTap: planning(2),
            ),
          ],
        );
      },
    );
  }
}

/// RN ProfileScreen.tsx:262-342 — avatar + the Display Name / Email /
/// Member since card. Avatar photo (`user.avatar_url`), its "Edit" overlay
/// and the editable name input are RN pieces with no Flutter data path:
/// openapi `User` has no avatar field and no PATCH /me, so this shows an
/// initials circle (no edit affordance) and the name/email as read-only
/// text. `email_verified` is likewise absent from `User`, so there is no
/// Verified pill — out of scope per "port only fields the app already has
/// data for" (AC-UI-PARITY-PROFILE deviations).
class _ProfileIdentityCard extends StatelessWidget {
  const _ProfileIdentityCard({required this.user});

  final AuthUser user;

  static const _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  String _memberSince(DateTime? createdAt) {
    if (createdAt == null) return 'Unknown';
    final local = createdAt.toLocal();
    return '${_months[local.month - 1]} ${local.day}, ${local.year}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = SbTheme.of(context);
    final source = user.displayName.isNotEmpty
        ? user.displayName
        : user.email.isNotEmpty
        ? user.email
        : '?';
    final initial = source.substring(0, 1).toUpperCase();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        CircleAvatar(
          key: const ValueKey('profile-avatar'),
          radius: 50,
          backgroundColor: colors.primary,
          child: Text(
            initial,
            style: const TextStyle(
              fontSize: 36,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: SbSpace.base),
        SbCard(
          variant: SbCardVariant.filled,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Display name',
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
              const SizedBox(height: SbSpace.xxs),
              Text(
                user.displayName,
                key: const ValueKey('profile-display-name'),
                style: const TextStyle(fontSize: 16),
              ),
              Divider(height: SbSpace.lg, color: colors.borderColor),
              Text(
                'Email',
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
              const SizedBox(height: SbSpace.xxs),
              Text(
                user.email,
                key: const ValueKey('profile-email'),
                style: const TextStyle(fontSize: 16),
              ),
              Divider(height: SbSpace.lg, color: colors.borderColor),
              Text(
                'Member since',
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
              const SizedBox(height: SbSpace.xxs),
              Text(
                _memberSince(user.createdAt),
                key: const ValueKey('profile-member-since'),
                style: const TextStyle(fontSize: 16),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// RN src/screens/main/ProfileScreen.tsx (the header avatar) with
/// src/features/budget/components/BudgetSyncSharingSection.tsx.
class _ProfilePage extends StatelessWidget {
  const _ProfilePage({required this.home, required this.month});

  final BudgetHome home;
  final String month;

  @override
  Widget build(BuildContext context) {
    final c = home.controller;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final busy = c.saving;
        final colors = SbTheme.of(context);
        VoidCallback? open(WidgetBuilder builder) =>
            busy ? null : () => unawaited(_push(context, builder));
        return _DrillPage(
          title: 'Profile',
          onSettings: () => unawaited(
            _push(
              context,
              (_) => _BudgetSettingsPage(home: home, month: month),
            ),
          ),
          children: [
            if (home.currentUser case final user?) ...[
              _ProfileIdentityCard(user: user),
              const SizedBox(height: SbSpace.base),
            ],
            const SbGroupLabel('Sync & sharing'),
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: SbSpace.md),
              child: Text(
                'Your budget lives on this device. Everyone in the household '
                'keeps their own copy, and the copies update each other — '
                'encrypted, so nothing readable is ever stored on our servers.',
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
            ),
            if (home.onBackup case final backup?)
              SbSettingRow(
                key: const ValueKey('budget-settings-backup-link'),
                icon: 'sync',
                title: 'Backup & Restore',
                subtitle: 'Encrypted backup and recovery phrase',
                onTap: busy ? null : () => unawaited(backup(context)),
              ),
            if (home.householdsBuilder case final households?)
              SbSettingRow(
                key: const ValueKey('budget-settings-households-link'),
                icon: 'home',
                title: 'Households',
                subtitle: 'Create or switch which budget this phone opens',
                onTap: open(households),
              ),
            SbSettingRow(
              key: const ValueKey('budget-settings-export-link'),
              icon: 'export',
              title: 'Export',
              subtitle: 'Download your budget as a spreadsheet',
              onTap: open(
                (_) => BudgetExportPage(
                  controller: c,
                  onSignOut: home.onLock,
                  preferences: home.exportScope == null
                      ? null
                      : ScopedExportPreferences(home.exportScope!),
                ),
              ),
            ),
            if (home.biometricLock case final lock?
                when home.biometricScope != null) ...[
              const SizedBox(height: SbSpace.sm),
              _BiometricInlineRow(
                lock: lock,
                scope: home.biometricScope!,
                rowKey: const ValueKey('profile-row-biometric'),
                toggleKey: const ValueKey('profile-toggle-biometric'),
              ),
            ],
            const SizedBox(height: SbSpace.base),
            SbSecondaryButton(
              key: const ValueKey('profile-sign-out'),
              label: 'Sign out',
              onPressed: busy
                  ? null
                  : () => unawaited(_confirmSignOut(context, home.onLock)),
            ),
            if (home.dataBuilder case final data?) ...[
              const SizedBox(height: SbSpace.xl),
              Divider(color: colors.error.withValues(alpha: 0.2)),
              const SizedBox(height: SbSpace.base),
              SbGroupLabel('Danger zone', color: colors.errorText),
              SbSettingRow(
                key: const ValueKey('profile-delete-account'),
                icon: 'privacy',
                title: 'Data & privacy',
                subtitle: 'Erase this device or delete your account',
                onTap: open(data),
              ),
            ],
            const SizedBox(height: SbSpace.xl),
            const SbGroupLabel('About'),
            SbSettingRow(
              key: const ValueKey('profile-terms-of-service'),
              icon: 'document-scan',
              title: 'Terms of Service',
              onTap: busy
                  ? null
                  : () => unawaited(
                      _push(
                        context,
                        (_) => const _NotPortedPage(
                          title: 'Terms of Service',
                          rnSource:
                              'src/screens/settings/TermsOfServiceScreen.tsx',
                        ),
                      ),
                    ),
            ),
            SbSettingRow(
              key: const ValueKey('profile-privacy-policy'),
              icon: 'privacy',
              title: 'Privacy Policy',
              onTap: busy
                  ? null
                  : () => unawaited(
                      _push(
                        context,
                        (_) => const _NotPortedPage(
                          title: 'Privacy Policy',
                          rnSource:
                              'src/screens/settings/PrivacyPolicyScreen.tsx',
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}

/// RN src/screens/notifications/NotificationsScreen.tsx `renderEmpty`
/// (testID notifications-empty-state, :530-550): a 40px bell icon, "No
/// Notifications" (title3 semibold) and the body line below. This app keeps
/// no notification history (U2 notes), so the list is always this state —
/// RN's Active/History segmented control and its separate
/// "active-reminders-empty-state" copy do not apply here.
class _NotificationsPage extends StatelessWidget {
  const _NotificationsPage();

  @override
  Widget build(BuildContext context) {
    final colors = SbTheme.of(context);
    return Scaffold(
      body: Column(
        children: [
          SbScreenHeader(
            title: 'Notifications',
            onBack: () => Navigator.of(context).maybePop(),
          ),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(SbSpace.xl),
                key: const ValueKey('notifications-empty-state'),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.notifications_outlined,
                      size: 40,
                      color: colors.textSecondary,
                    ),
                    const SizedBox(height: SbSpace.md),
                    Text(
                      'No Notifications',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: SbSpace.sm),
                    Text(
                      "You're all caught up! New notifications will appear "
                      'here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
