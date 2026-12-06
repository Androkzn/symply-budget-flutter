// AC-UI-01 critical flows: backup & restore, and data & privacy.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/auth/auth.dart';
import 'package:symply_budget_flutter/backup/backup_destinations.dart';
import 'package:symply_budget_flutter/backup/backup_page.dart';
import 'package:symply_budget_flutter/backup/backup_service.dart';
import 'package:symply_budget_flutter/data/data_controls.dart';

import '../backup/backup_page_test.dart' show FakeBackupFolder, FakeBackupOps;
import '../data/account_deletion_test.dart' show Rig;
import 'quality_harness.dart';

const _file = 'symply-budget-backup.json';
const _phrase =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

class _BrokenFolder extends FakeBackupFolder {
  @override
  Future<List<BackupFileEntry>> list() async =>
      throw const FileSystemException('unreadable');
}

Future<FakeBackupOps> _backup(
  WidgetTester tester, {
  FakeBackupFolder? folder,
  FakeBackupOps? ops,
}) async {
  final library = folder ?? (FakeBackupFolder()..files[_file] = '{"file":1}');
  final service = ops ?? FakeBackupOps();
  await tester.pumpWidget(
    qualityApp(
      BackupPage(
        service: service,
        saveTo: library,
        library: library,
        share: library,
        pickFile: () async => null,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return service;
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.scrollUntilVisible(
    finder,
    120,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _restorePanel(WidgetTester tester, {FakeBackupOps? ops}) async {
  await _backup(tester, ops: ops);
  await _tapKey(tester, 'backup-entry-$_file');
  await tester.enterText(find.byKey(const ValueKey('restore-phrase')), _phrase);
  await tester.pump();
}

Rig _rig() => Rig(Directory.systemTemp.createTempSync('uiq-data'));

Future<Rig> _data(WidgetTester tester, {Rig? rig}) async {
  final r = rig ?? _rig();
  await tester.pumpWidget(qualityApp(DataControlsPage(controls: r.controls)));
  await tester.pumpAndSettle();
  return r;
}

void main() {
  testWidgets('backup & restore: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'backup', (t) => _backup(t));
  });

  testWidgets('restore phrase panel: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'restore-phrase', (t) => _restorePanel(t));
  });

  testWidgets('restore plan: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'restore-plan', (t) async {
      await _restorePanel(t);
      await _tapKey(t, 'restore-confirm');
      expect(find.byKey(const ValueKey('restore-plan')), findsOneWidget);
    });
  });

  testWidgets('recovery phrase sheet: phone/tablet, light/dark', (
    tester,
  ) async {
    await auditScreen(tester, 'recovery-phrase', (t) async {
      await _backup(t);
      await _tapKey(t, 'backup-show-phrase');
    });
  });

  testWidgets('restore failure: the reason is shown beside the panel', (
    tester,
  ) async {
    await auditScreen(tester, 'restore-error', (t) async {
      await _restorePanel(
        t,
        ops: FakeBackupOps()
          ..previewFailure = const BackupFailure(BackupFailureKind.wrongPhrase),
      );
      await _tapKey(t, 'restore-confirm');
      await expectMessage(t, 'did not open this backup');
    });
  });

  testWidgets('unreadable backup folder: a message, not an empty list', (
    tester,
  ) async {
    await auditScreen(tester, 'backup-list-error', (t) async {
      await _backup(t, folder: _BrokenFolder());
      await expectMessage(t, 'Could not read the backups');
    });
  });

  testWidgets('keyboard: Tab reaches Back up now and Enter starts it', (
    tester,
  ) async {
    applySurface(tester, phoneLight);
    final ops = await _backup(tester);
    await expectKeyboardActivation(
      tester,
      find.byKey(const ValueKey('backup-now')),
      key: LogicalKeyboardKey.enter,
      activated: () => ops.calls.contains('create'),
    );
  });

  testWidgets('keyboard: Space on a backup opens the restore panel', (
    tester,
  ) async {
    applySurface(tester, tabletDark);
    await _backup(tester);
    await expectKeyboardActivation(
      tester,
      find.byKey(const ValueKey('backup-entry-$_file')),
      key: LogicalKeyboardKey.space,
      activated: () => find
          .byKey(const ValueKey('restore-phrase-panel'))
          .evaluate()
          .isNotEmpty,
    );
  });

  testWidgets('data & privacy: phone/tablet, light/dark', (tester) async {
    await auditScreen(tester, 'data-privacy', (t) => _data(t));
  });

  testWidgets('data & privacy delete confirmation: phone/tablet, light/dark', (
    tester,
  ) async {
    await auditScreen(tester, 'data-delete-panel', (t) async {
      await _data(t);
      await _tapKey(t, 'data-delete-account');
    });
  });

  testWidgets('offline account deletion: the reason is shown', (tester) async {
    await auditScreen(tester, 'data-offline', (t) async {
      final rig = _rig()
        ..api.outcomes.add(const AuthFailure(AuthFailureKind.unavailable));
      await _data(t, rig: rig);
      await _tapKey(t, 'data-delete-account');
      await t.ensureVisible(find.byKey(const ValueKey('data-delete-confirm')));
      await t.pumpAndSettle();
      await t.runAsync(() async {
        await t.tap(find.byKey(const ValueKey('data-delete-confirm')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await t.pump();
      await expectMessage(t, 'Could not reach the server');
    });
  });

  testWidgets('keyboard: Tab reaches Delete account and Enter asks first', (
    tester,
  ) async {
    applySurface(tester, phoneDark);
    final rig = await _data(tester);
    await expectKeyboardActivation(
      tester,
      find.byKey(const ValueKey('data-delete-account')),
      key: LogicalKeyboardKey.enter,
      activated: () =>
          find.byKey(const ValueKey('data-delete-panel')).evaluate().isNotEmpty,
    );
    expect(rig.api.deletes, isEmpty);
  });
}
