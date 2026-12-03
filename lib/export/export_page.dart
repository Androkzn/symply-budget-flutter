import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../domain/budget_controller.dart';
import 'budget_export.dart';

abstract interface class ExportPreferences {
  Future<Set<ExportSection>?> read();
  Future<void> write(Set<ExportSection> sections);
}

class ScopedExportPreferences implements ExportPreferences {
  ScopedExportPreferences(this.scope, {FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(resetOnError: false),
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.unlocked_this_device,
            ),
          );
  final String scope;
  final FlutterSecureStorage _storage;
  Future<String> get _key async =>
      'symply.export.selection.v1.${(await Sha256().hash(utf8.encode(scope))).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  @override
  Future<Set<ExportSection>?> read() async {
    final raw = await _storage.read(key: await _key);
    if (raw == null) return null;
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value['v'] != 1 ||
        value['sections'] is! Map<String, dynamic>) {
      throw const FormatException('Invalid export selection');
    }
    final sections = value['sections'] as Map<String, dynamic>;
    if (sections.values.any((v) => v is! bool)) {
      throw const FormatException('Invalid export selection');
    }
    // RN defaults newly added or unspecified sections to included.
    return {
      for (final section in ExportSection.values)
        if (sections[section.name] != false) section,
    };
  }

  @override
  Future<void> write(Set<ExportSection> sections) async => _storage.write(
    key: await _key,
    value: jsonEncode({
      'v': 1,
      'sections': {
        for (final s in ExportSection.values) s.name: sections.contains(s),
      },
    }),
  );
}

class BudgetExportArtifact {
  const BudgetExportArtifact(this.name, this.mimeType, this.bytes);
  final String name;
  final String mimeType;
  final Uint8List bytes;
}

typedef ExportShare = Future<void> Function(
  BudgetExportArtifact artifact,
  Rect origin,
);

Future<void> shareBudgetArtifact(
  BudgetExportArtifact artifact,
  Rect origin,
) async {
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile.fromData(artifact.bytes, mimeType: artifact.mimeType)],
      fileNameOverrides: [artifact.name],
      sharePositionOrigin: origin,
    ),
  );
}

class BudgetExportPage extends StatefulWidget {
  const BudgetExportPage({
    super.key,
    required this.controller,
    this.preferences,
    this.share = shareBudgetArtifact,
    this.onSignOut,
  });
  final BudgetController controller;
  final ExportPreferences? preferences;
  final ExportShare share;
  final VoidCallback? onSignOut;
  @override
  State<BudgetExportPage> createState() => _BudgetExportPageState();
}

class _BudgetExportPageState extends State<BudgetExportPage> {
  Set<ExportSection> _selected = {};
  bool _loading = true;
  bool _sharing = false;
  bool _xlsx = true;
  String? _error;
  Future<void> _preferenceWrites = Future<void>.value();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final saved = await widget.preferences?.read();
      if (mounted) {
        setState(() => _selected = saved ?? ExportSection.values.toSet());
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Your saved selection could not be loaded. Choose the sections to export.',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _select(Set<ExportSection> selected) async {
    setState(() {
      _selected = selected;
      _error = null;
    });
    try {
      final write = _preferenceWrites.then<void>((_) async {
        await widget.preferences?.write(
          Set<ExportSection>.unmodifiable(selected),
        );
      });
      _preferenceWrites = write.catchError((Object _) {});
      await write;
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Your selection could not be saved. The current selection will be used.',
        );
      }
    }
  }

  Future<void> _export(BuildContext buttonContext) async {
    if (_sharing ||
        _loading ||
        _selected.isEmpty ||
        widget.controller.locked ||
        widget.controller.saving) {
      return;
    }
    setState(() {
      _sharing = true;
      _error = null;
    });
    try {
      final view = widget.controller.view;
      final now = DateTime.now().toUtc();
      final tables = budgetExportTables(
        view,
        selected: _selected,
        exportedAt: now,
      );
      final artifact = BudgetExportArtifact(
        budgetExportFileName(
          now,
          view.settings?.fields['name'] as String? ?? '',
          xlsx: _xlsx,
        ),
        _xlsx
            ? 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
            : 'text/plain',
        _xlsx
            ? workbookXlsx(tables)
            : Uint8List.fromList(
                utf8.encode(csvBundleText(tables, exportedAt: now)),
              ),
      );
      final box = buttonContext.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) {
        throw StateError('Share position unavailable');
      }
      await widget.share(artifact, box.localToGlobal(Offset.zero) & box.size);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Your budget could not be exported. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (context, _) {
      final blocked = _loading || _sharing || widget.controller.saving;
      return Scaffold(
        appBar: AppBar(
          title: const Text('Export budget'),
          actions: [
            if (widget.onSignOut != null)
              IconButton(
                onPressed: widget.onSignOut,
                tooltip: 'Sign out',
                icon: const Icon(Icons.logout),
              ),
          ],
        ),
        body: widget.controller.locked
            ? const Center(child: Text('Budget unavailable'))
            : SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    const Text('Choose what to export'),
                    const SizedBox(height: 8),
                    const Text(
                      'Share a spreadsheet or a text file with CSV sections.',
                    ),
                    if (_loading) const LinearProgressIndicator(),
                    RadioGroup<bool>(
                      groupValue: _xlsx,
                      onChanged: (value) {
                        if (!blocked && value != null) {
                          setState(() => _xlsx = value);
                        }
                      },
                      child: Column(
                        children: [
                          RadioListTile<bool>(
                            title: const Text('Excel (.xlsx)'),
                            value: true,
                            enabled: !blocked,
                          ),
                          RadioListTile<bool>(
                            title: const Text('CSV text (.csv.txt)'),
                            value: false,
                            enabled: !blocked,
                          ),
                        ],
                      ),
                    ),
                    Row(
                      children: [
                        TextButton(
                          onPressed: blocked
                              ? null
                              : () => _select(ExportSection.values.toSet()),
                          child: const Text('Enable all'),
                        ),
                        TextButton(
                          onPressed: blocked ? null : () => _select({}),
                          child: const Text('Disable all'),
                        ),
                      ],
                    ),
                    for (final section in ExportSection.values)
                      CheckboxListTile(
                        title: Text(section.label),
                        value: _selected.contains(section),
                        onChanged: blocked
                            ? null
                            : (value) {
                                final next = {..._selected};
                                if (value == true) {
                                  next.add(section);
                                } else {
                                  next.remove(section);
                                }
                                _select(next);
                              },
                      ),
                    if (_error != null)
                      Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    const SizedBox(height: 16),
                    Builder(
                      builder: (buttonContext) => FilledButton.icon(
                        onPressed: blocked || _selected.isEmpty
                            ? null
                            : () => _export(buttonContext),
                        icon: const Icon(Icons.ios_share),
                        label: Text(
                          _sharing ? 'Preparing export…' : 'Share export',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      );
    },
  );
}
