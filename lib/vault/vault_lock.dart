import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// The vault is held by another engine (a background wake or the foreground
/// app) and did not become free within the caller's wait. Nothing was written.
class VaultBusy implements Exception {
  const VaultBusy();
  @override
  String toString() => 'VaultBusy';
}

/// Exclusion between every isolate and process that opens the same vault
/// directory: the foreground app engine and WorkManager's background engine
/// (AC-BG-01). Held for vault writes and for a whole sync round.
///
/// Why a lease file and not `RandomAccessFile.lock`: Dart's file lock is a
/// POSIX `fcntl` record lock, which is owned by the *process*, so two isolates
/// in one process both acquire it (WorkManager runs its engine in the app
/// process). An `O_EXCL` create is atomic for every isolate and process.
///
/// The holder refreshes the file's mtime every [heartbeat]; a file not
/// refreshed for [staleAfter] belongs to an isolate that died mid-round (for
/// example WorkManager stopping the engine) and is broken. Within one isolate
/// the lock is reentrant, so a write inside the isolate's own round enters.
///
/// A killed process cannot wait out [staleAfter] usefully, so the lease also
/// records the holder's pid and a holder that is provably gone (its
/// `/proc/<pid>` is absent: Android and Linux; both engines share one uid, so
/// the entry is visible while the holder lives) is broken at once. Anything
/// not provable (another platform, an unreadable lease, a recycled pid) falls
/// back to the [staleAfter] timeout, so exclusion is never weakened.
class VaultLock {
  VaultLock._(this.path, this.staleAfter, this.heartbeat);

  /// One handle per lock file per isolate, so reentrancy is tracked once.
  factory VaultLock.at(
    String path, {
    Duration staleAfter = const Duration(seconds: 30),
    Duration heartbeat = const Duration(seconds: 5),
  }) => _handles.putIfAbsent(
    path,
    () => VaultLock._(path, staleAfter, heartbeat),
  );

  /// The lock file next to the vault snapshots in [directory].
  factory VaultLock.forDirectory(Directory directory) =>
      VaultLock.at('${directory.path}/.vault.lock');

  /// Whether process [pid] is alive: null when this platform cannot say.
  /// Replaceable in tests.
  @visibleForTesting
  static bool? Function(int pid) processAlive = _procAlive;

  static bool? _procAlive(int pid) {
    if (!(Platform.isAndroid || Platform.isLinux)) return null;
    // Without a readable /proc (hidepid, sandbox) absence proves nothing.
    if (!Directory('/proc/self').existsSync()) return null;
    return Directory('/proc/$pid').existsSync();
  }

  static final _handles = <String, VaultLock>{};
  static final _random = Random.secure();

  final String path;
  final Duration staleAfter;
  final Duration heartbeat;

  int _depth = 0;
  String? _token;
  Timer? _beat;
  Future<bool>? _pending;

  /// Whether this isolate holds the lock now.
  bool get held => _depth > 0;

  /// Take the lock without waiting. False when another isolate holds it.
  Future<bool> tryAcquire() async {
    if (_depth > 0) {
      _depth++;
      return true;
    }
    // Two callers in this isolate share one attempt; both then hold it.
    final attempt = _pending ??= _attempt().whenComplete(() => _pending = null);
    if (!await attempt) return false;
    _depth++;
    return true;
  }

  /// Wait up to [wait] for the lock, polling every [poll].
  Future<void> acquire({
    Duration wait = const Duration(seconds: 30),
    Duration poll = const Duration(milliseconds: 100),
  }) async {
    final deadline = DateTime.now().add(wait);
    while (!await tryAcquire()) {
      if (!DateTime.now().isBefore(deadline)) throw const VaultBusy();
      await Future<void>.delayed(poll);
    }
  }

  Future<void> release() async {
    if (_depth == 0) return;
    if (--_depth > 0) return;
    _beat?.cancel();
    _beat = null;
    final token = _token;
    _token = null;
    final file = File(path);
    try {
      // Only remove our own lease: a stale-broken one now belongs to another.
      if (await file.readAsString() == token) await file.delete();
    } on FileSystemException {
      // Already gone.
    }
  }

  /// Run [body] holding the lock, waiting up to [wait] for it.
  Future<T> guard<T>(
    Future<T> Function() body, {
    Duration wait = const Duration(seconds: 30),
  }) async {
    await acquire(wait: wait);
    try {
      return await body();
    } finally {
      await release();
    }
  }

  Future<bool> _attempt() async {
    final file = File(path);
    for (var tries = 0; tries < 2; tries++) {
      try {
        await file.parent.create(recursive: true);
        await file.create(exclusive: true);
      } on FileSystemException {
        if (!await _breakIfStale(file)) return false;
        continue;
      }
      final token = base64Url.encode(
        List<int>.generate(16, (_) => _random.nextInt(256)),
      );
      await file.writeAsString('$pid:$token', flush: true);
      _token = '$pid:$token';
      _beat = Timer.periodic(heartbeat, (_) {
        unawaited(file.setLastModified(DateTime.now()).catchError((_) {}));
      });
      return true;
    }
    return false;
  }

  Future<bool> _breakIfStale(File file) async {
    try {
      final holder = await _deadHolder(file);
      if (holder != null) {
        // Delete only the lease we judged: a new holder may have replaced it.
        if (await file.readAsString() != holder) return true;
        await file.delete();
        return true;
      }
      final modified = await file.lastModified();
      if (DateTime.now().difference(modified) < staleAfter) return false;
      await file.delete();
      return true;
    } on FileSystemException {
      // Released between our create and stat: try again.
      return true;
    }
  }

  /// The lease content when its recorded holder process is provably dead.
  Future<String?> _deadHolder(File file) async {
    final content = await file.readAsString();
    final holderPid = int.tryParse(content.split(':').first);
    // Our own pid is a live isolate (or this one): never judged here.
    if (holderPid == null || holderPid <= 0 || holderPid == pid) return null;
    return processAlive(holderPid) == false ? content : null;
  }
}
