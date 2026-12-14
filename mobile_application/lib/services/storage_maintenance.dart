import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'edge_pack.dart';
import 'history_database.dart';

/// Only disposable playback files are eligible. Pending journal recordings
/// live under application support and never enter this list.
class StorageMaintenance {
  static const limit = 80 * 1024 * 1024;
  static Future<void> _tail = Future.value();
  static Future<void> _enqueue(Future<void> Function() action) {
    final task = _tail.then((_) => action());
    _tail = task.catchError((Object e) {
      debugPrint('Cache maintenance: ${e.runtimeType}');
    });
    return task;
  }

  static Future<void> start(HistoryDatabase history, String? avatar) async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final cutoff = DateTime.now().subtract(const Duration(days: 1));
      await for (final file in docs.list(followLinks: false)) {
        if (file is File &&
            RegExp(
              r'^avatar_\d+\.(jpg|jpeg|png|webp|heic)$',
              caseSensitive: false,
            ).hasMatch(p.basename(file.path)) &&
            file.path != avatar &&
            (await file.lastModified()).isBefore(cutoff)) {
          await file.delete();
        }
      }
      await _enqueue(
        () async => trim(
          await getTemporaryDirectory(),
          references: await history.audioPaths(),
        ),
      );
    } catch (e) {
      debugPrint('Storage cleanup: ${e.runtimeType}');
    }
  }

  static Future<List<({File file, int size, DateTime time})>> clips(
    Directory dir,
  ) async {
    final items = <({File file, int size, DateTime time})>[];
    await for (final f in dir.list(followLinks: false)) {
      if (f is! File ||
          !RegExp(r'^(voice_|tts_).+\.wav$').hasMatch(p.basename(f.path))) {
        continue;
      }
      final stat = await f.stat();
      if (stat.type == FileSystemEntityType.file) {
        items.add((file: f, size: stat.size, time: stat.modified));
      }
    }
    return items;
  }

  static Future<void> trim(
    Directory dir, {
    int budget = limit,
    Set<String>? references,
    Set<String> remove = const {},
  }) async {
    final items = await clips(dir)
      ..sort((a, b) => b.time.compareTo(a.time));
    int kept = 0;
    for (final item in items) {
      final name = item.file.path;
      final orphan =
          references != null &&
          !references.contains(name) &&
          DateTime.now().difference(item.time) > const Duration(hours: 24);
      if (remove.contains(name) || orphan || kept + item.size > budget) {
        try {
          await item.file.delete();
        } on FileSystemException {
          continue;
        }
      } else {
        kept += item.size;
      }
    }
  }

  static Future<void> removeClips(
    List<String> paths,
    HistoryDatabase? db,
  ) async {
    if (db == null) return;
    await _enqueue(() async {
      final shared = await db.audioPaths();
      await trim(
        await getTemporaryDirectory(),
        remove: paths.toSet().difference(shared),
      );
    }).catchError((Object _) {});
  }

  static Future<void> clear() =>
      _enqueue(() async => trim(await getTemporaryDirectory(), budget: 0));
  static Future<String> cache(String kind, Uint8List bytes) =>
      _write(kind, bytes);
  static Future<String> _write(String kind, Uint8List bytes) async {
    if (kind != 'voice' && kind != 'tts') throw ArgumentError.value(kind);
    final dir = await getTemporaryDirectory();
    final target = File(
      p.join(dir.path, '${kind}_${DateTime.now().microsecondsSinceEpoch}.wav'),
    );
    await _enqueue(() async {
      if (bytes.length > limit) throw StateError('Clip too large');
      await target.writeAsBytes(bytes, flush: true);
      await trim(dir);
    });
    return target.path;
  }

  static Future<int> size(Directory dir) async {
    var total = 0;
    if (await dir.exists()) {
      await for (final f in dir.list(recursive: true, followLinks: false)) {
        if (f is File) total += (await f.stat()).size;
      }
    }
    return total;
  }

  static Future<int> modelBytes(Directory support) async =>
      await size(Directory(p.join(support.path, 'models'))) +
      await size(
        Directory(p.join(support.path, 'emotion-${EdgePack.revision}')),
      );

  static Future<Map<String, int>> measure() async {
    final support = await getApplicationSupportDirectory();
    final items = await clips(await getTemporaryDirectory());
    final db = HistoryDatabase.current;
    return {
      if (db != null) ...await db.sizes(),
      'Cached audio': items.fold<int>(0, (sum, c) => sum + c.size),
      'Pending recordings': await size(
        Directory(p.join(support.path, 'pending_recordings')),
      ),
      'Offline models': await modelBytes(support),
    };
  }
}
