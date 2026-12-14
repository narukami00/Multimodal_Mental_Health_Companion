import 'dart:convert';
import 'history_database.dart';
import 'storage_maintenance.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/data/data_registry.dart';
import '../domain/export/backup.dart';
import 'account_service.dart';
import 'check_in_reminder_service.dart';
import 'check_in_widget_service.dart';
import 'forest_widget_service.dart';
import 'secure_storage.dart';
import 'pairing_key_store.dart';

/// Where a backup file goes to and comes from. Android's own document picker, so the person chooses the place
/// (their files, Drive, a USB stick) and Solace never needs storage permission or an internet connection.
abstract class BackupFiles {
  /// Offers [bytes] to be saved as [name]. False when the person backs out or the phone refuses.
  Future<bool> save(String name, Uint8List bytes);

  /// Lets the person pick a file; null when they back out.
  Future<Uint8List?> pick();

  /// Closes the app and opens it again, so everything starts from what is now stored.
  Future<void> restart();
}

class PlatformBackupFiles implements BackupFiles {
  const PlatformBackupFiles();

  static const _channel = MethodChannel(
    'com.sysmentalhealth.solace_mobile/file_transfer',
  );

  @override
  Future<bool> save(String name, Uint8List bytes) async {
    try {
      return await _channel.invokeMethod<bool>('save', {
            'name': name,
            'bytes': bytes,
          }) ??
          false;
    } catch (error) {
      debugPrint('[Backup] save failed: ${error.runtimeType}');
      return false;
    }
  }

  @override
  Future<Uint8List?> pick() async {
    try {
      return await _channel.invokeMethod<Uint8List>('pick');
    } catch (error) {
      debugPrint('[Backup] pick failed: ${error.runtimeType}');
      return null;
    }
  }

  @override
  Future<void> restart() async {
    try {
      await _channel.invokeMethod<void>('restart');
    } catch (error) {
      debugPrint('[Backup] restart failed: ${error.runtimeType}');
    }
  }
}

enum SaveOutcome { saved, cancelled }

/// What picking a backup gave: a file ready to restore, nothing (the person backed out), or a reason.
class PickedBackup {
  const PickedBackup.ready(Backup this.backup) : problem = null;
  const PickedBackup.cancelled() : backup = null, problem = null;
  const PickedBackup.rejected(BackupProblem this.problem) : backup = null;

  final Backup? backup;
  final BackupProblem? problem;

  bool get isCancelled => backup == null && problem == null;
}

/// Taking everything out, putting it back, and erasing it: the person's data is theirs.
class DataOwnership {
  DataOwnership({
    Future<SharedPreferences> Function()? preferences,
    BackupFiles? files,
    Future<Directory> Function()? recordingsDirectory,
    Future<Directory> Function()? documentsDirectory,
    SecureKeyValueStore? secureStore,
    Future<void> Function()? stopReminders,
    Future<void> Function()? signOut,
    DateTime Function()? now,
  }) : _preferences = preferences ?? SharedPreferences.getInstance,
       files = files ?? const PlatformBackupFiles(),
       _recordingsDirectory = recordingsDirectory ?? _defaultRecordings,
       _documentsDirectory =
           documentsDirectory ?? getApplicationDocumentsDirectory,
       _secureStore = secureStore,
       _stopReminders =
           stopReminders ??
           CheckInReminderService.instance.cancelAllNotifications,
       _signOut = signOut ?? AccountService.instance.signOut,
       _now = now ?? DateTime.now;

  static final DataOwnership instance = DataOwnership();

  static const _secureListKeys = <String>{'sessions.records', 'safety.events'};
  static const _secureStringKeys = <String>{
    'solace_chat_conversations_v2',
    'memory.moments',
    'memory.momentTombstones',
    'memory.userFacts',
    'memory.identitySummary',
    'memory.factScannedTurns',
    'profile.baseline',
    'profile.therapist_contact',
    'consent.ledger',
  };

  final Future<SharedPreferences> Function() _preferences;
  final BackupFiles files;
  final Future<Directory> Function() _recordingsDirectory;
  final Future<Directory> Function() _documentsDirectory;
  final SecureKeyValueStore? _secureStore;
  final Future<void> Function() _stopReminders;
  final Future<void> Function() _signOut;
  final DateTime Function() _now;

  static Future<Directory> _defaultRecordings() async {
    final base = await getApplicationSupportDirectory();
    return Directory('${base.path}${Platform.pathSeparator}pending_recordings');
  }

  /// The name a backup is offered under, e.g. `solace-backup-2026-11-07.json`.
  String fileName() {
    final d = _now();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'solace-backup-${d.year}-${two(d.month)}-${two(d.day)}.json';
  }

  Future<SecureKeyValueStore?> _resolveSecureStore() async {
    if (_secureStore != null) return _secureStore;
    final cipher = AndroidKeystoreCipher();
    if (!await cipher.isAvailable()) return null;
    return SecureKeyValueStore(
      directoryProvider: () async {
        final docs = await _documentsDirectory();
        return Directory('${docs.path}${Platform.pathSeparator}secure_stores');
      },
      cipher: cipher,
    );
  }

  Future<String> backupText() async {
    final prefs = await _preferences();
    await prefs.reload();
    final map = <String, Object>{
      for (final key in prefs.getKeys())
        if (keyInBackup(key)) key: prefs.get(key)!,
    };
    final store = await _resolveSecureStore();
    if (store != null) {
      for (final key in _secureListKeys) {
        if (!keyInBackup(key) || map.containsKey(key)) continue;
        final list = await store.readStringList(key);
        if (list.isNotEmpty) map[key] = list;
      }
      for (final key in _secureStringKeys) {
        if (!keyInBackup(key) || map.containsKey(key)) continue;
        final value = await store.readString(key);
        if (value != null) map[key] = value;
      }
    }
    final history = HistoryDatabase.current;
    if (history != null) map.addAll(await history.exportRows());
    // Both the secure store and preferences can hold journal records.
    final records = map['sessions.records'];
    if (records is List<String>) {
      map['sessions.records'] = records.where((raw) {
        try {
          final entry = jsonDecode(raw);
          return entry is Map && entry['private'] != true;
        } on FormatException {
          // An unreadable entry cannot be confirmed safe to export.
          return false;
        }
      }).toList();
    } else if (records is String) {
      final entries = jsonDecode(records) as List;
      map['sessions.records'] = jsonEncode(
        entries.whereType<Map>().where((e) => e['private'] != true).toList(),
      );
    }
    return buildBackup(
      // What the registry calls tied to this phone (the server address, the widget's line) is not part of a copy.
      preferences: map,
      createdAt: _now(),
    );
  }

  /// Offers a full copy to be saved wherever the person likes.
  Future<SaveOutcome> exportBackup() async {
    final text = await backupText();
    final saved = await files.save(
      fileName(),
      Uint8List.fromList(utf8.encode(text)),
    );
    return saved ? SaveOutcome.saved : SaveOutcome.cancelled;
  }

  /// Lets the person pick a backup and checks it. Nothing is changed yet.
  Future<PickedBackup> pickBackup() async {
    final bytes = await files.pick();
    if (bytes == null) return const PickedBackup.cancelled();
    final String text;
    try {
      text = utf8.decode(bytes);
    } catch (_) {
      return const PickedBackup.rejected(BackupProblem.notABackup);
    }
    final result = parseBackup(text);
    final backup = result.backup;
    return backup == null
        ? PickedBackup.rejected(result.problem!)
        : PickedBackup.ready(backup);
  }

  /// Replaces everything on this phone with the backup, then restarts so every screen reads the restored data.
  Future<void> restore(Backup backup) async {
    // Checked before anything is removed: a copy whose saved entries cannot be read at all is refused whole.
    if (!sessionRecordsAreValid(backup.entries)) {
      throw const FormatException(
        'backup has damaged session records; nothing was changed',
      );
    }
    final prefs = await _preferences();
    // Replace what a copy holds; keep what belongs to this phone (the server address stays working).
    for (final key in prefs.getKeys().toList()) {
      if (keyInBackup(key)) await prefs.remove(key);
    }
    for (final entry in backup.entries.entries) {
      if (!keyInBackup(entry.key)) continue;
      switch (entry.value) {
        case BackupString(:final value):
          await prefs.setString(entry.key, value);
        case BackupBool(:final value):
          await prefs.setBool(entry.key, value);
        case BackupInt(:final value):
          await prefs.setInt(entry.key, value);
        case BackupDouble(:final value):
          await prefs.setDouble(entry.key, value);
        case BackupList(:final value):
          await prefs.setStringList(entry.key, value);
      }
    }
    await _deleteSecureStores();
    await _deleteRecordings();
    await _step('clear playback', StorageMaintenance.clear);
    await _stopReminders();
    await files.restart();
  }

  /// Erases everything Solace keeps on this phone, then restarts into a fresh start.
  /// The downloaded models are not the person's data and stay (they can be removed in Permissions & privacy).
  Future<void> eraseEverything() async {
    final prefs = await _preferences();
    await _step('forget pairing keys', PairingKeyStore.instance.clearAll);
    await prefs.clear();
    await _deleteSecureStores();
    await _deleteAvatars();
    await _deleteRecordings();
    await _step('delete voice clips', _deleteVoiceClips);
    await _step('clear playback', StorageMaintenance.clear);
    await _step('delete forest widget image', _deleteForestWidgetImage);
    await _step('clear home widgets', _clearWidgets);
    await _step('stop reminders', _stopReminders);
    await _step('sign out', _signOut);
    await files.restart();
  }

  /// Runs one erase step. A failure is logged and the remaining steps still run.
  Future<void> _step(String label, Future<void> Function() run) async {
    try {
      await run();
    } catch (error) {
      debugPrint(
        '[Backup] could not $label during erase: ${error.runtimeType}',
      );
    }
  }

  /// Chat voice clips are written as temporary WAV files (`voice_<time>.wav`).
  Future<void> _deleteVoiceClips() async {
    final tmp = await getTemporaryDirectory();
    if (!await tmp.exists()) return;
    await for (final entity in tmp.list()) {
      final name = entity.uri.pathSegments.last;
      if (entity is! File ||
          !name.startsWith('voice_') ||
          !name.endsWith('.wav')) {
        continue;
      }
      try {
        await entity.delete();
      } catch (error) {
        debugPrint(
          '[Backup] could not delete a voice clip: ${error.runtimeType}',
        );
      }
    }
  }

  Future<void> _deleteForestWidgetImage() async {
    final dir = await getApplicationSupportDirectory();
    for (final name in const [
      'forest_widget_tree.png',
      'forest_widget_tree.png.tmp',
    ]) {
      final file = File('${dir.path}${Platform.pathSeparator}$name');
      try {
        if (await file.exists()) await file.delete();
      } catch (error) {
        debugPrint(
          '[Backup] could not delete the forest widget image: ${error.runtimeType}',
        );
      }
    }
  }

  /// Clears what the home-screen widgets were given and redraws them empty.
  Future<void> _clearWidgets() async {
    await _step('clear the check-in widget line', () async {
      await HomeWidget.saveWidgetData<String>(
        CheckInWidgetService.promptKey,
        null,
      );
    });
    await _step('clear the forest widget data', () async {
      await HomeWidget.saveWidgetData<String>(
        ForestWidgetService.treeKey,
        null,
      );
      await HomeWidget.saveWidgetData<bool>(ForestWidgetService.waterKey, null);
    });
    await _step('update the widget', () async {
      await HomeWidget.updateWidget(
        androidName: CheckInWidgetService.androidWidgetName,
      );
    });
  }

  Future<void> _deleteSecureStores() async {
    await HistoryDatabase.current?.close();
    try {
      final docs = await _documentsDirectory();
      final dir = Directory(
        '${docs.path}${Platform.pathSeparator}secure_stores',
      );
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (error) {
      debugPrint(
        '[Backup] could not clear encrypted stores: ${error.runtimeType}',
      );
    }
  }

  Future<void> _deleteAvatars() async {
    try {
      final docs = await _documentsDirectory();
      if (!await docs.exists()) return;
      await for (final entity in docs.list()) {
        if (entity is File &&
            entity.uri.pathSegments.last.startsWith('avatar_')) {
          await entity.delete();
        }
      }
    } catch (error) {
      debugPrint('[Backup] could not clear avatars: ${error.runtimeType}');
    }
  }

  Future<void> _deleteRecordings() async {
    try {
      final dir = await _recordingsDirectory();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (error) {
      debugPrint('[Backup] could not clear recordings: ${error.runtimeType}');
    }
  }
}
