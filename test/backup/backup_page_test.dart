// Backup & Restore page (RN BudgetBackupScreen, RecoveryPhraseSheet,
// RestoreProgressCard): flow, confirmation, hook ordering, error states and
// semantics, against a scripted BackupOperations.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:symply_budget_flutter/backup/backup_destinations.dart';
import 'package:symply_budget_flutter/backup/backup_page.dart';
import 'package:symply_budget_flutter/backup/backup_service.dart';

const _phrase =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

const _counts = LedgerCounts(
  accounts: 2,
  categories: 1,
  transactions: 3,
  monthlyBudgets: 1,
  wishes: 1,
  wishEntries: 2,
  operations: 12,
);

class FakeBackupOps implements BackupOperations {
  final calls = <String>[];
  bool phraseCreated = true;
  BackupFailure? previewFailure, applyFailure;
  Completer<void>? previewGate;
  RestorePreview plan = RestorePreview.forTesting(3, const [
    RestoreSection(
      ledgerId: 'personal',
      name: 'Personal',
      action: RestoreAction.adopt,
      counts: _counts,
      isActive: true,
    ),
    RestoreSection(
      ledgerId: 'hh',
      name: 'Cottage',
      action: RestoreAction.notOnDevice,
    ),
  ]);

  @override
  Future<({String phrase, bool created})> recoveryPhrase() async {
    calls.add('phrase');
    return (phrase: _phrase, created: false);
  }

  @override
  Future<String> rotatePhrase() async {
    calls.add('rotate');
    return _phrase;
  }

  @override
  Future<BackupArchive> createBackup() async {
    calls.add('create');
    return BackupArchive(
      json: '{"sealed":true}',
      phrase: _phrase,
      phraseIsNew: phraseCreated,
      fileName: 'symply-budget-backup.json',
      coverage: const [LedgerCoverage('personal', 'Personal', _counts)],
      ledgerDigests: const {'personal': 'abc'},
      createdAt: DateTime.utc(2026, 12, 5),
    );
  }

  @override
  Future<RestorePreview> preview(
    String fileJson,
    String phrase, {
    RestoreProgressCallback? onProgress,
  }) async {
    calls.add('preview:$fileJson:$phrase');
    onProgress?.call(
      const RestoreProgress(RestoreStage.derivingKey, 0.08, 'Decrypting…'),
    );
    await previewGate?.future;
    if (previewFailure case final failure?) throw failure;
    return plan;
  }

  @override
  Future<RestoreOutcome> apply(
    RestorePreview preview, {
    RestoreProgressCallback? onProgress,
  }) async {
    calls.add('apply');
    if (applyFailure case final failure?) throw failure;
    return RestoreOutcome(preview.sections, const {'personal': 'abc'});
  }
}

class FakeBackupFolder implements BackupDestination, BackupLibrary {
  final files = <String, String>{};

  @override
  BackupDestinationKind get kind => BackupDestinationKind.device;
  @override
  String get label => 'This device';
  @override
  bool get unattended => true;

  @override
  Future<BackupSaveResult> save(
    String fileName,
    String archiveJson, {
    Rect? origin,
  }) async {
    files[fileName] = archiveJson;
    return BackupSaveResult(BackupSaveStatus.saved, kind, fileName: fileName);
  }

  @override
  Future<List<BackupFileEntry>> list() async => [
    for (final name in files.keys)
      BackupFileEntry(
        id: name,
        name: name,
        size: files[name]!.length,
        source: kind,
        modifiedAt: DateTime(2026, 12, 5, 9, 30),
      ),
  ];

  @override
  Future<String> read(BackupFileEntry entry) async => files[entry.name]!;
}

void main() {
  late FakeBackupOps ops;
  late FakeBackupFolder folder;
  late List<String> hooks;

  setUp(() {
    ops = FakeBackupOps();
    folder = FakeBackupFolder();
    hooks = [];
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: BackupPage(
          service: ops,
          saveTo: folder,
          library: folder,
          beforeRestore: () async => hooks.add('before'),
          afterRestore: () async => hooks.add('after'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pumpAndSettle();
  }

  Future<void> startRestore(WidgetTester tester) async {
    folder.files['symply-budget-backup.json'] = '{"file":1}';
    await pump(tester);
    await tap(tester, 'backup-entry-symply-budget-backup.json');
    await tester.enterText(
      find.byKey(const ValueKey('restore-phrase')),
      _phrase,
    );
    await tap(tester, 'restore-confirm');
  }

  testWidgets('first backup shows the phrase sheet; Done needs confirmation', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('No backup yet'), findsOneWidget);
    expect(find.text('No backups on this device yet.'), findsOneWidget);
    await tap(tester, 'backup-now');
    expect(ops.calls, ['create']);
    expect(folder.files, {'symply-budget-backup.json': '{"sealed":true}'});
    expect(find.text('Your recovery phrase'), findsOneWidget);
    expect(find.bySemanticsLabel('Word 12: about'), findsOneWidget);
    expect(find.bySemanticsLabel('Word 1: abandon'), findsOneWidget);
    final done = find.byKey(const ValueKey('recovery-phrase-done'));
    expect(tester.widget<FilledButton>(done).onPressed, isNull);
    // Dismissing by tapping outside is not allowed for a new phrase.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('Your recovery phrase'), findsOneWidget);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await tap(tester, 'recovery-phrase-copy');
    expect(copied, _phrase);
    expect(find.text('Copied'), findsOneWidget);
    await tap(tester, 'recovery-phrase-confirm');
    await tap(tester, 'recovery-phrase-done');
    expect(find.text('Your recovery phrase'), findsNothing);
    expect(find.text('Backed up'), findsOneWidget);
    expect(find.text('Backed up 1 budget to this device.'), findsOneWidget);
  });

  testWidgets('later backups reuse the phrase without showing it', (
    tester,
  ) async {
    ops.phraseCreated = false;
    await pump(tester);
    await tap(tester, 'backup-now');
    expect(find.text('Your recovery phrase'), findsNothing);
    await tap(tester, 'backup-show-phrase');
    expect(find.text('Your recovery phrase'), findsOneWidget);
    expect(find.byKey(const ValueKey('recovery-phrase-confirm')), findsNothing);
    await tap(tester, 'recovery-phrase-done');
    await tap(tester, 'backup-rotate-phrase');
    expect(find.textContaining('sealed with the new phrase'), findsOneWidget);
    await tap(tester, 'rotate-phrase-confirm');
    expect(ops.calls.last, 'rotate');
    expect(
      find.byKey(const ValueKey('recovery-phrase-confirm')),
      findsOneWidget,
    );
  });

  testWidgets('restore: plan is confirmed before the hooks and apply run', (
    tester,
  ) async {
    await startRestore(tester);
    expect(ops.calls, ['preview:{"file":1}:$_phrase']);
    expect(find.text('Restore this backup?'), findsOneWidget);
    expect(
      find.text('Personal: Replaces the empty budget on this device'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Cottage: Not on this device — join that household'),
      findsOneWidget,
    );
    expect(hooks, isEmpty);
    await tap(tester, 'restore-apply');
    expect(ops.calls.last, 'apply');
    expect(hooks, ['before', 'after']);
    expect(find.byKey(const ValueKey('restore-result')), findsOneWidget);
    expect(find.text('Personal restored onto this device.'), findsOneWidget);
    expect(find.text('3 transactions'), findsOneWidget);
    expect(find.text('2 wish notes and links'), findsOneWidget);
    expect(find.byKey(const ValueKey('restore-phrase-panel')), findsNothing);
  });

  testWidgets('cancelling the confirmation changes nothing', (tester) async {
    await startRestore(tester);
    await tap(tester, 'restore-cancel-apply');
    expect(ops.calls.where((c) => c == 'apply'), isEmpty);
    expect(hooks, isEmpty);
    expect(
      find.text('Restore cancelled. Nothing was changed.'),
      findsOneWidget,
    );
  });

  for (final kind in [
    BackupFailureKind.wrongPhrase,
    BackupFailureKind.invalidPhrase,
    BackupFailureKind.corruptHeader,
    BackupFailureKind.unsupportedVersion,
    BackupFailureKind.truncated,
  ]) {
    testWidgets('preview failure ${kind.name} is shown; nothing applied', (
      tester,
    ) async {
      ops.previewFailure = BackupFailure(kind);
      await startRestore(tester);
      expect(find.byKey(const ValueKey('backup-error')), findsOneWidget);
      expect(find.text(backupFailureMessage(kind)), findsOneWidget);
      expect(find.text('Restore this backup?'), findsNothing);
      expect(ops.calls.where((c) => c == 'apply'), isEmpty);
      expect(hooks, isEmpty);
      // The file and phrase panel stay, ready for another attempt.
      expect(
        find.byKey(const ValueKey('restore-phrase-panel')),
        findsOneWidget,
      );
    });
  }

  testWidgets('apply failure is shown and the budget is still rebuilt', (
    tester,
  ) async {
    ops.applyFailure = const BackupFailure(BackupFailureKind.storage);
    await startRestore(tester);
    await tap(tester, 'restore-apply');
    expect(hooks, ['before', 'after']);
    expect(
      find.text(backupFailureMessage(BackupFailureKind.storage)),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('restore-result')), findsNothing);
  });

  testWidgets('progress card announces the stage while verifying', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    ops.previewGate = Completer<void>();
    folder.files['symply-budget-backup.json'] = '{"file":1}';
    await pump(tester);
    await tap(tester, 'backup-entry-symply-budget-backup.json');
    await tester.enterText(
      find.byKey(const ValueKey('restore-phrase')),
      _phrase,
    );
    await tester.ensureVisible(find.byKey(const ValueKey('restore-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('restore-confirm')));
    await tester.pump();
    expect(
      find.bySemanticsLabel('Restoring your budget. Decrypting…'),
      findsOneWidget,
    );
    expect(find.text('Restoring…'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('backup-now'), skipOffstage: false),
    );
    expect(button.onPressed, isNull);
    ops.previewGate!.complete();
    await tester.pumpAndSettle();
    await tap(tester, 'restore-cancel-apply');
    expect(find.byKey(const ValueKey('restore-progress')), findsNothing);
    handle.dispose();
  });

  testWidgets('an empty phrase is refused without calling the service', (
    tester,
  ) async {
    folder.files['symply-budget-backup.json'] = '{"file":1}';
    await pump(tester);
    expect(
      find.bySemanticsLabel(RegExp('^Restore backup from 2026-12-05 09:30')),
      findsOneWidget,
    );
    await tap(tester, 'backup-entry-symply-budget-backup.json');
    await tap(tester, 'restore-confirm');
    expect(
      find.text('Enter the 12-word recovery phrase for this backup.'),
      findsOneWidget,
    );
    expect(ops.calls, isEmpty);
    await tap(tester, 'restore-cancel');
    expect(find.byKey(const ValueKey('restore-phrase-panel')), findsNothing);
  });
}
