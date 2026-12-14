import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models/session_record.dart';
import '../../services/secure_storage.dart';
import '../contracts/repository_contracts.dart';

class SharedPreferencesSessionRepository implements SessionRepository {
  SharedPreferencesSessionRepository(this._preferences, {SecureKeyValueStore? secureStore})
      : _secureStore = secureStore;

  static const _sessionsKey = 'sessions.records';

  final SharedPreferences _preferences;
  final SecureKeyValueStore? _secureStore;

  @override
  Future<SessionRecord?> findById(String id) async {
    final sessions = await listSessions();
    for (final session in sessions) {
      if (session.id == id) return session;
    }
    return null;
  }

  /// Every stored entry: the ones that read back as records, and the raw text of any that do not. Damaged entries are
  /// hidden from the journal but written back unchanged, so saving something else never deletes them (they still
  /// travel in an export and are removed by an erase).
  Future<(List<SessionRecord>, List<String>)> _readAll() async {
    final encodedSessions = _secureStore != null
        ? await _secureStore.readStringList(_sessionsKey, legacyPreferences: _preferences)
        : (_preferences.getStringList(_sessionsKey) ?? const []);
    final sessions = <SessionRecord>[];
    final damaged = <String>[];

    for (final encoded in encodedSessions) {
      try {
        final decoded = jsonDecode(encoded);
        if (decoded is Map<String, dynamic>) {
          sessions.add(SessionRecord.fromMap(decoded));
        } else {
          damaged.add(encoded);
        }
      } catch (e) {
        // Skip one damaged record (bad JSON or bad field types) instead of blocking the journal.
        // No user content is logged.
        debugPrint('[Sessions] Skipped a damaged saved entry: ${e.runtimeType}');
        damaged.add(encoded);
      }
    }
    return (sessions, damaged);
  }

  @override
  Future<List<SessionRecord>> listSessions() async {
    final (sessions, _) = await _readAll();
    sessions.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return List.unmodifiable(sessions);
  }

  Future<void> _writeAll(Iterable<SessionRecord> sessions, List<String> damaged) async {
    final sorted = sessions.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final encoded = [...sorted.map((item) => jsonEncode(item.toMap())), ...damaged];
    if (_secureStore != null) {
      await _secureStore.writeStringList(_sessionsKey, encoded);
    } else {
      await _preferences.setStringList(_sessionsKey, encoded);
    }
  }

  @override
  Future<void> delete(String id) => deleteMany([id]);

  @override
  Future<void> deleteMany(Iterable<String> ids) async {
    final wanted = ids.toSet();
    final (sessions, damaged) = await _readAll();
    await _writeAll(sessions.where((item) => !wanted.contains(item.id)), damaged);
  }

  @override
  Future<void> save(SessionRecord session) async {
    final (sessions, damaged) = await _readAll();
    await _writeAll([...sessions.where((item) => item.id != session.id), session], damaged);
  }
}
