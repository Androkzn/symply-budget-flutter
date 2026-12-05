/// Backup & Restore page (RN `src/screens/budget/BudgetBackupScreen.tsx`,
/// `src/components/backup/RecoveryPhraseSheet.tsx`,
/// `src/components/backup/RestoreProgressCard.tsx` at e112797).
///
/// Standalone: the parent owns navigation and passes the hooks that quiesce
/// and rebuild the in-memory budget around a restore (see
/// `backup_composition.dart`).
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'backup_destinations.dart';
import 'backup_service.dart';

/// A file chosen outside the app's backup folder (e.g. a platform picker).
typedef PickedBackupFile = ({String name, String json});

String backupFailureMessage(BackupFailureKind kind) => switch (kind) {
  BackupFailureKind.locked => 'Your budget is locked. Open it, then try again.',
  BackupFailureKind.invalidPhrase => 'That is not a valid recovery phrase. Check the 12 words and their spelling.',
  BackupFailureKind.wrongPhrase => 'That phrase did not open this backup. Check the words — the backup file is still here.',
  BackupFailureKind.notABackup => 'This file is not a Symply Budget backup.',
  BackupFailureKind.corruptHeader =>
    'This backup file is damaged or not a Symply backup.',
  BackupFailureKind.unsupportedVersion => 'This backup was made by a newer version of Symply Budget. Update the app, then try again.',
  BackupFailureKind.truncated =>
    'This backup file is incomplete. Copy it again from where you saved it.',
  BackupFailureKind.damaged =>
    'This backup opened, but its contents are damaged and cannot be restored.',
  BackupFailureKind.nothingToRestore =>
    'Nothing in this backup can be restored on this device.',
  BackupFailureKind.conflict =>
    'This backup conflicts with the budget on this device.',
  BackupFailureKind.changed =>
    'Your budget changed while the backup was being checked. Try again.',
  BackupFailureKind.storage =>
    'Your data could not be saved just now. Please try again.',
  BackupFailureKind.nothingToBackUp => 'There is nothing to back up yet.',
};

String restoreActionText(RestoreAction action) => switch (action) {
  RestoreAction.merge =>
    'Merged into this budget — entries already here are kept',
  RestoreAction.adopt => 'Replaces the empty budget on this device',
  RestoreAction.create => 'Added to this device as your personal budget',
  RestoreAction.notOnDevice =>
    'Not on this device — join that household here first, then restore',
  RestoreAction.damaged => 'Damaged — cannot be restored',
  RestoreAction.conflict => 'Conflicts with this device — cannot be restored',
};

class BackupPage extends StatefulWidget {
  const BackupPage({
    required this.service,
    required this.saveTo,
    required this.library,
    this.share,
    this.beforeRestore,
    this.afterRestore,
    this.pickFile,
    super.key,
  });

  final BackupOperations service;

  /// Where "Back up now" writes (RN `device`).
  final BackupDestination saveTo;

  /// Where restore lists files from (RN on-device archives).
  final BackupLibrary library;

  /// Optional share-sheet destination for an existing backup file.
  final BackupDestination? share;

  /// Lock the in-memory budget and stop sync before the vault is replaced.
  final Future<void> Function()? beforeRestore;

  /// Rebuild the budget from the vault; runs after every apply attempt.
  final Future<void> Function()? afterRestore;

  /// Choose a file elsewhere (needs a platform picker; see README).
  final Future<PickedBackupFile?> Function()? pickFile;

  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  final _phrase = TextEditingController();
  final _scroll = ScrollController();
  List<BackupFileEntry>? _entries;
  bool _listFailed = false;
  bool _busy = false;
  String? _error;
  String? _notice;
  ({String name, String json})? _pending;
  RestoreProgress? _progress;
  RestoreOutcome? _outcome;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  @override
  void dispose() {
    _phrase.clear();
    _phrase.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    try {
      final entries = await widget.library.list();
      if (mounted) {
        setState(() {
          _entries = entries;
          _listFailed = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _entries = const [];
          _listFailed = true;
        });
      }
    }
  }

  void _fail(Object error) {
    if (!mounted) return;
    setState(
      () => _error = error is BackupFailure
          ? backupFailureMessage(error.kind)
          : backupFailureMessage(BackupFailureKind.storage),
    );
    _reveal();
  }

  /// Bring the message area into view: the top normally, or the end of the
  /// list (beside the restore panel) while a file is chosen.
  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      unawaited(
        _scroll.animateTo(
          _pending == null ? 0 : position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  Future<void> _backUp() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
      _outcome = null;
    });
    try {
      final archive = await widget.service.createBackup();
      final saved = await widget.saveTo.save(archive.fileName, archive.json);
      if (saved.status != BackupSaveStatus.saved &&
          saved.status != BackupSaveStatus.shared) {
        throw const BackupFailure(BackupFailureKind.storage);
      }
      await _reload();
      if (!mounted) return;
      final count = archive.coverage.length;
      setState(
        () => _notice =
            'Backed up ${count == 1 ? '1 budget' : '$count budgets'} to '
            '${widget.saveTo.label.toLowerCase()}.',
      );
      if (archive.phraseIsNew) {
        await showRecoveryPhraseSheet(
          context,
          phrase: archive.phrase,
          intro: 'These 12 words seal every backup you make from now on. Save them once and you are covered.',
          requireConfirmation: true,
        );
      }
    } on BackupFailure catch (error) {
      _fail(error);
    } catch (_) {
      _fail(const BackupFailure(BackupFailureKind.storage));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showPhrase() async {
    if (_busy) return;
    setState(() => _error = null);
    try {
      final phrase = await widget.service.recoveryPhrase();
      if (!mounted) return;
      await showRecoveryPhraseSheet(
        context,
        phrase: phrase.phrase,
        intro: 'This one phrase opens every backup from this device. Anyone who has it can read your budget.',
        requireConfirmation: phrase.created,
      );
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _rotatePhrase() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Create a new phrase?'),
        content: const Text(
          'Backups made from now on will be sealed with the new phrase. The ones you already have keep the old one — if you have not saved it, they can never be opened again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('rotate-phrase-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Create new'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final phrase = await widget.service.rotatePhrase();
      if (!mounted) return;
      await showRecoveryPhraseSheet(
        context,
        phrase: phrase,
        intro: 'This is your new recovery phrase, and every backup from now on is sealed with it.',
        requireConfirmation: true,
      );
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _choose(BackupFileEntry entry) async {
    if (_busy) return;
    setState(() {
      _error = null;
      _notice = null;
      _outcome = null;
    });
    try {
      final json = await widget.library.read(entry);
      if (mounted) setState(() => _pending = (name: entry.name, json: json));
    } catch (_) {
      _fail(const BackupFailure(BackupFailureKind.storage));
    }
  }

  Future<void> _pick() async {
    if (_busy || widget.pickFile == null) return;
    try {
      final picked = await widget.pickFile!();
      if (picked != null && mounted) {
        setState(() {
          _pending = picked;
          _error = null;
          _outcome = null;
        });
      }
    } catch (_) {
      _fail(const BackupFailure(BackupFailureKind.storage));
    }
  }

  void _cancelRestore() {
    _phrase.clear();
    setState(() => _pending = null);
  }

  void _onProgress(RestoreProgress update) {
    if (mounted) setState(() => _progress = update);
  }

  Future<void> _restore() async {
    final pending = _pending;
    if (_busy || pending == null) return;
    final phrase = _phrase.text.trim();
    if (phrase.isEmpty) {
      setState(
        () => _error = 'Enter the 12-word recovery phrase for this backup.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
      _outcome = null;
    });
    RestorePreview? preview;
    try {
      preview = await widget.service.preview(
        pending.json,
        phrase,
        onProgress: _onProgress,
      );
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
      _fail(error);
      return;
    }
    if (!mounted) return;
    final confirmed = await _confirm(preview);
    if (!mounted) return;
    if (confirmed != true) {
      setState(() {
        _busy = false;
        _progress = null;
        _notice = 'Restore cancelled. Nothing was changed.';
      });
      _reveal();
      return;
    }
    try {
      await widget.beforeRestore?.call();
      final outcome = await widget.service.apply(
        preview,
        onProgress: _onProgress,
      );
      _phrase.clear();
      if (mounted) {
        setState(() {
          _outcome = outcome;
          _pending = null;
        });
        _reveal();
      }
    } catch (error) {
      _fail(error);
    } finally {
      try {
        await widget.afterRestore?.call();
      } catch (_) {
        // The vault-access controller reports its own state.
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<bool?> _confirm(RestorePreview preview) => showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: Text(
        preview.canApply ? 'Restore this backup?' : 'Nothing to restore',
      ),
      content: SingleChildScrollView(
        child: Column(
          key: const ValueKey('restore-plan'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final section in preview.sections)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '${section.name}: ${restoreActionText(section.action)}',
                  key: ValueKey('restore-plan-${section.ledgerId}'),
                ),
              ),
            if (preview.canApply && preview.partial)
              const Text(
                'Only the budgets above that can be restored will change.',
              ),
            if (preview.canApply)
              const Text(
                'Your data is replaced or merged only after you confirm.',
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('restore-cancel-apply'),
          onPressed: () => Navigator.pop(context, false),
          child: Text(preview.canApply ? 'Cancel' : 'Close'),
        ),
        if (preview.canApply)
          FilledButton(
            key: const ValueKey('restore-apply'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restore'),
          ),
      ],
    ),
  );

  Future<void> _shareEntry(BackupFileEntry entry, BuildContext anchor) async {
    final share = widget.share;
    if (share == null || _busy) return;
    final box = anchor.findRenderObject() as RenderBox?;
    try {
      final json = await widget.library.read(entry);
      await share.save(
        entry.name,
        json,
        origin: box != null && box.hasSize
            ? box.localToGlobal(Offset.zero) & box.size
            : null,
      );
    } catch (_) {
      _fail(const BackupFailure(BackupFailureKind.storage));
    }
  }

  String _entryLabel(BackupFileEntry entry) {
    final at = entry.modifiedAt?.toLocal();
    if (at == null) return entry.name;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    final latest = entries == null || entries.isEmpty ? null : entries.first;
    // Messages sit where the member is looking: beside the restore panel while
    // a file is chosen, otherwise at the top (RN scrolls to the top).
    final status = <Widget>[
      if (_progress case final progress?)
        RestoreProgressCard(
          key: const ValueKey('restore-progress'),
          progress: progress.progress,
          label: progress.message,
        ),
      if (_error case final error?)
        Semantics(
          liveRegion: true,
          child: Card(
            key: const ValueKey('backup-error'),
            color: Theme.of(context).colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(error),
            ),
          ),
        ),
      if (_notice case final notice?)
        Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(notice, key: const ValueKey('backup-notice')),
          ),
        ),
      if (_outcome case final outcome?) _OutcomeCard(outcome: outcome),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Backup & Restore')),
      body: ListView(
        key: const ValueKey('backup-page'),
        controller: _scroll,
        padding: const EdgeInsets.all(16),
        children: [
          if (_pending == null) ...status,
          Card(
            key: const ValueKey('backup-status'),
            child: ListTile(
              leading: Icon(
                latest == null ? Icons.cloud_off_outlined : Icons.verified,
              ),
              title: Text(latest == null ? 'No backup yet' : 'Backed up'),
              subtitle: Text(
                latest == null
                    ? 'If you lose this phone, your budget goes with it. Back up once to be safe.'
                    : 'Latest backup ${_entryLabel(latest)} on this device.',
              ),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            key: const ValueKey('backup-now'),
            onPressed: _busy ? null : _backUp,
            icon: const Icon(Icons.backup_outlined),
            label: Text(_busy && _pending == null ? 'Working…' : 'Back up now'),
          ),
          const SizedBox(height: 8),
          const Text(
            'Sealed with your 12-word phrase — the same one every time. Every budget on this device goes into one encrypted file.',
          ),
          const SizedBox(height: 8),
          ListTile(
            key: const ValueKey('backup-show-phrase'),
            leading: const Icon(Icons.key_outlined),
            title: const Text('Recovery phrase'),
            subtitle: const Text('Show the 12 words that open your backups'),
            onTap: _busy ? null : _showPhrase,
          ),
          ListTile(
            key: const ValueKey('backup-rotate-phrase'),
            leading: const Icon(Icons.autorenew),
            title: const Text('Create a new phrase'),
            onTap: _busy ? null : _rotatePhrase,
          ),
          const Divider(),
          Text('Restore', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          const Text(
            'Restoring never removes entries already on this device. You confirm before anything changes.',
          ),
          if (entries == null)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (entries.isEmpty)
            Padding(
              key: const ValueKey('backup-empty'),
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                _listFailed
                    ? 'Could not read the backups saved on this device.'
                    : 'No backups on this device yet.',
              ),
            )
          else
            for (final entry in entries)
              Semantics(
                button: true,
                label: 'Restore backup from ${_entryLabel(entry)}',
                excludeSemantics: false,
                child: ListTile(
                  key: ValueKey('backup-entry-${entry.name}'),
                  selected: _pending?.name == entry.name,
                  leading: const Icon(Icons.restore),
                  title: Text(_entryLabel(entry)),
                  subtitle: Text(
                    '${entry.name} · ${(entry.size / 1024).ceil()} KB',
                  ),
                  onTap: _busy ? null : () => _choose(entry),
                  trailing: widget.share == null
                      ? null
                      : Builder(
                          builder: (anchor) => IconButton(
                            tooltip: 'Share backup ${entry.name}',
                            icon: const Icon(Icons.ios_share),
                            onPressed: _busy
                                ? null
                                : () => _shareEntry(entry, anchor),
                          ),
                        ),
                ),
              ),
          if (widget.pickFile != null)
            OutlinedButton.icon(
              key: const ValueKey('backup-pick-file'),
              onPressed: _busy ? null : _pick,
              icon: const Icon(Icons.folder_open),
              label: const Text('Choose a backup file…'),
            ),
          if (_pending case final pending?)
            Card(
              key: const ValueKey('restore-phrase-panel'),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Enter the recovery phrase',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    Text(
                      'The 12 words from when ${pending.name} was made. Decrypting runs on this device and can take a while.',
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      key: const ValueKey('restore-phrase'),
                      controller: _phrase,
                      enabled: !_busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: TextInputType.visiblePassword,
                      minLines: 2,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Recovery phrase (12 words)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 8),
                    FilledButton(
                      key: const ValueKey('restore-confirm'),
                      onPressed: _busy ? null : _restore,
                      child: Text(_busy ? 'Restoring…' : 'Verify & restore'),
                    ),
                    if (!_busy)
                      TextButton(
                        key: const ValueKey('restore-cancel'),
                        onPressed: _cancelRestore,
                        child: const Text('Cancel'),
                      ),
                  ],
                ),
              ),
            ),
          if (_pending != null) ...status,
        ],
      ),
    );
  }
}

class _OutcomeCard extends StatelessWidget {
  const _OutcomeCard({required this.outcome});
  final RestoreOutcome outcome;

  @override
  Widget build(BuildContext context) {
    final restored = outcome.restored;
    final skipped = outcome.sections.where((s) => !s.applicable).toList();
    return Semantics(
      liveRegion: true,
      child: Card(
        key: const ValueKey('restore-result'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                restored.length == 1
                    ? '${restored.single.name} restored onto this device.'
                    : 'Restored ${restored.length} budgets.',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              for (final section in restored) ...[
                if (restored.length > 1) Text(section.name),
                for (final line in section.counts?.lines ?? const <String>[])
                  Row(
                    children: [
                      const Icon(Icons.check, size: 16, color: Colors.green),
                      const SizedBox(width: 4),
                      Text(line),
                    ],
                  ),
              ],
              for (final section in skipped)
                Text('${section.name}: ${restoreActionText(section.action)}'),
            ],
          ),
        ),
      ),
    );
  }
}

/// RN `RestoreProgressCard`: title + stage label + bar, one semantics node.
class RestoreProgressCard extends StatelessWidget {
  const RestoreProgressCard({
    required this.progress,
    required this.label,
    this.title = 'Restoring your budget',
    super.key,
  });
  final double progress;
  final String label;
  final String title;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    label: '$title. $label',
    excludeSemantics: true,
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(label),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: progress.clamp(0, 1)),
          ],
        ),
      ),
    ),
  );
}

/// RN `RecoveryPhraseSheet`: the 12 numbered words, the loss warning, Copy,
/// and (for a new phrase) an explicit "I have written them down" before Done.
Future<void> showRecoveryPhraseSheet(
  BuildContext context, {
  required String phrase,
  String? intro,
  bool requireConfirmation = false,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  isDismissible: !requireConfirmation,
  enableDrag: !requireConfirmation,
  builder: (context) => RecoveryPhraseSheet(
    phrase: phrase,
    intro: intro,
    requireConfirmation: requireConfirmation,
  ),
);

class RecoveryPhraseSheet extends StatefulWidget {
  const RecoveryPhraseSheet({
    required this.phrase,
    this.intro,
    this.requireConfirmation = false,
    super.key,
  });
  final String phrase;
  final String? intro;
  final bool requireConfirmation;

  @override
  State<RecoveryPhraseSheet> createState() => _RecoveryPhraseSheetState();
}

class _RecoveryPhraseSheetState extends State<RecoveryPhraseSheet> {
  bool _confirmed = false;
  bool _copied = false;

  @override
  Widget build(BuildContext context) {
    final words = widget.phrase.split(' ');
    return SafeArea(
      child: SingleChildScrollView(
        key: const ValueKey('recovery-phrase-sheet'),
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Your recovery phrase',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            if (widget.intro case final intro?) ...[
              const SizedBox(height: 8),
              Text(intro),
            ],
            const SizedBox(height: 12),
            Wrap(
              key: const ValueKey('recovery-phrase-words'),
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < words.length; i++)
                  Semantics(
                    label: 'Word ${i + 1}: ${words[i]}',
                    excludeSemantics: true,
                    child: Chip(
                      key: ValueKey('recovery-phrase-word-${i + 1}'),
                      label: Text('${i + 1}. ${words[i]}'),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'Lose these words and the backup is gone — nobody can open it without them, not even us.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const ValueKey('recovery-phrase-copy'),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: widget.phrase));
                if (mounted) setState(() => _copied = true);
              },
              icon: const Icon(Icons.copy),
              label: Text(_copied ? 'Copied' : 'Copy'),
            ),
            if (widget.requireConfirmation)
              CheckboxListTile(
                key: const ValueKey('recovery-phrase-confirm'),
                value: _confirmed,
                onChanged: (value) => setState(() => _confirmed = value!),
                title: const Text('I have written down these 12 words'),
                controlAffinity: ListTileControlAffinity.leading,
              ),
            FilledButton(
              key: const ValueKey('recovery-phrase-done'),
              onPressed: !widget.requireConfirmation || _confirmed
                  ? () => Navigator.pop(context)
                  : null,
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
  }
}
