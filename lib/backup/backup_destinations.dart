/// Where an encrypted backup file lands and where restore reads it from.
///
/// Ports the destination split of RN
/// `src/features/budget/local/backup/backupDestinations.ts` (e112797): the
/// sealed bundle is produced elsewhere (`backup_service.dart`); this module only
/// decides *where the bytes land*. Every destination stores the exact same
/// sealed file, so a backup written to one restores from any other.
///
/// Implemented here: `device` (the app's own Documents folder, RN
/// `budgetBackupDirectory()` = `<documents>/budget-backups/`) and `share` (the
/// platform share sheet). `files`, `googleDrive` and `dropbox` are named so a
/// later slice (SB-BACKUP-3) plugs in by implementing [BackupDestination] and
/// [BackupLibrary] without touching the service or the page.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// RN `BudgetBackupDestination`.
enum BackupDestinationKind { device, files, googleDrive, dropbox, share }

/// RN `BudgetBackupSaveStatus` (the subset a local destination can produce;
/// `needsAuth`/`unsupported` are reserved for cloud destinations).
enum BackupSaveStatus {
  saved,
  shared,
  cancelled,
  unsupported,
  needsAuth,
  failed,
}

class BackupSaveResult {
  const BackupSaveResult(
    this.status,
    this.destination, {
    this.fileName,
    this.location,
  });
  final BackupSaveStatus status;
  final BackupDestinationKind destination;
  final String? fileName;

  /// Local path or provider id, for display only.
  final String? location;
}

/// One stored backup file that a [BackupLibrary] can read back.
class BackupFileEntry {
  const BackupFileEntry({
    required this.id,
    required this.name,
    required this.size,
    required this.source,
    this.modifiedAt,
  });

  /// Opaque to callers: a path for `device`, a file id for a cloud provider.
  final String id;
  final String name;
  final int size;
  final DateTime? modifiedAt;
  final BackupDestinationKind source;
}

/// Somewhere a sealed file can be written.
abstract interface class BackupDestination {
  BackupDestinationKind get kind;
  String get label;

  /// RN `autoBackupSupports`: can run with nobody watching.
  bool get unattended;
  Future<BackupSaveResult> save(
    String fileName,
    String archiveJson, {
    Rect? origin,
  });
}

/// Somewhere backups can be listed and read for restore.
abstract interface class BackupLibrary {
  BackupDestinationKind get kind;
  Future<List<BackupFileEntry>> list();
  Future<String> read(BackupFileEntry entry);
}

/// RN `BudgetBackupRetention`. `replace` (the RN default) rewrites one file;
/// `dated` keeps timestamped copies. Both write the identical sealed bundle.
enum BackupRetention { replace, dated }

/// RN `ARCHIVE_NAME_STEM`.
const backupFileStem = 'symply-budget-backup';

/// RN `bundleBackupFileName` + `localArchiveStamp` (local wall time).
String bundleBackupFileName(BackupRetention retention, DateTime now) {
  if (retention == BackupRetention.replace) return '$backupFileStem.json';
  String two(int value) => value.toString().padLeft(2, '0');
  final local = now.toLocal();
  return '${local.year}-${two(local.month)}-${two(local.day)}-'
      '${two(local.hour)}${two(local.minute)}-$backupFileStem.json';
}

bool isBackupFileName(String name) =>
    name.endsWith('.json') &&
    name.contains(backupFileStem) &&
    !name.contains('/') &&
    !name.startsWith('.');

/// RN `device`: `<app documents>/budget-backups/`. Survives restarts; it does
/// not survive an app-data wipe or uninstall (RN: "Fastest — lost with the
/// phone"). Writes are atomic: a temporary file is flushed, then renamed, so a
/// failed write never destroys the previous backup.
class DeviceBackupFolder implements BackupDestination, BackupLibrary {
  DeviceBackupFolder(this.directory);
  final Directory directory;

  static const dirName = 'budget-backups';

  static Future<DeviceBackupFolder> open() async => DeviceBackupFolder(
    Directory('${(await getApplicationDocumentsDirectory()).path}/$dirName'),
  );

  @override
  BackupDestinationKind get kind => BackupDestinationKind.device;
  @override
  String get label => 'This device';
  @override
  bool get unattended => true;

  File _file(String name) {
    if (!isBackupFileName(name)) throw ArgumentError('Invalid backup name');
    return File('${directory.path}/$name');
  }

  @override
  Future<BackupSaveResult> save(
    String fileName,
    String archiveJson, {
    Rect? origin,
  }) async {
    final target = _file(fileName);
    await directory.create(recursive: true);
    final random = Random.secure();
    final suffix = List.generate(
      8,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final temporary = File('${directory.path}/.$fileName.$suffix.tmp');
    try {
      await temporary.writeAsString(archiveJson, flush: true);
      await temporary.rename(target.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
    return BackupSaveResult(
      BackupSaveStatus.saved,
      kind,
      fileName: fileName,
      location: target.path,
    );
  }

  @override
  Future<List<BackupFileEntry>> list() async {
    if (!await directory.exists()) return const [];
    final entries = <BackupFileEntry>[];
    await for (final item in directory.list(followLinks: false)) {
      if (item is! File) continue;
      final name = item.uri.pathSegments.last;
      if (!isBackupFileName(name)) continue;
      final stat = await item.stat();
      entries.add(
        BackupFileEntry(
          id: item.path,
          name: name,
          size: stat.size,
          modifiedAt: stat.modified,
          source: kind,
        ),
      );
    }
    entries.sort((a, b) {
      final time = b.modifiedAt!.compareTo(a.modifiedAt!);
      return time != 0 ? time : b.name.compareTo(a.name);
    });
    return List.unmodifiable(entries);
  }

  @override
  Future<String> read(BackupFileEntry entry) async {
    if (entry.source != kind) throw ArgumentError('Not a device backup');
    final bytes = await _file(entry.name).readAsBytes();
    // Not UTF-8 is reported by the service as a damaged file.
    return utf8.decode(bytes, allowMalformed: true);
  }

  Future<void> delete(BackupFileEntry entry) async {
    final file = _file(entry.name);
    if (await file.exists()) await file.delete();
  }
}

typedef ShareFiles = Future<ShareResult> Function(ShareParams params);

/// RN `share`: the plain share sheet. Never unattended.
class ShareBackupDestination implements BackupDestination {
  ShareBackupDestination({ShareFiles? share})
    : _share = share ?? SharePlus.instance.share;
  final ShareFiles _share;

  @override
  BackupDestinationKind get kind => BackupDestinationKind.share;
  @override
  String get label => 'Share';
  @override
  bool get unattended => false;

  @override
  Future<BackupSaveResult> save(
    String fileName,
    String archiveJson, {
    Rect? origin,
  }) async {
    final result = await _share(
      ShareParams(
        files: [
          XFile.fromData(
            Uint8List.fromList(utf8.encode(archiveJson)),
            mimeType: 'application/json',
          ),
        ],
        fileNameOverrides: [fileName],
        sharePositionOrigin: origin,
      ),
    );
    return BackupSaveResult(
      result.status == ShareResultStatus.dismissed
          ? BackupSaveStatus.cancelled
          : BackupSaveStatus.shared,
      kind,
      fileName: fileName,
    );
  }
}
