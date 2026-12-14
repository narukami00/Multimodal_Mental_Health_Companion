import 'secure_storage.dart';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Stores Single-User pairing keys strictly bound to each server's normalized
/// origin (`https://host:port`), preventing a key for one server from ever
/// being transmitted to a different host.
class PairingKeyStore {
  PairingKeyStore({bool inMemory = false}) : _inMemory = inMemory;

  static final PairingKeyStore instance = PairingKeyStore();

  static const String _prefKey = 'companion_pairing_keys_v1';

  final bool _inMemory;
  SecureKeyValueStore? secureStore;
  Map<String, String>? _cache;

  /// Normalizes a server URI into a canonical origin key (`scheme://host:port`).
  static String originKey(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final port = uri.hasPort
        ? uri.port
        : (scheme == 'https' || scheme == 'wss' ? 443 : 80);
    final normalizedScheme = scheme == 'wss'
        ? 'https'
        : (scheme == 'ws' ? 'http' : scheme);
    return '$normalizedScheme://$host:$port';
  }

  Future<Map<String, String>> _load() async {
    if (_cache != null) return _cache!;
    if (_inMemory) {
      _cache = <String, String>{};
      return _cache!;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final store = secureStore;
      final raw = store == null
          ? prefs.getString(_prefKey)
          : await store.readString(_prefKey, legacyPreferences: prefs);
      if (raw == null || raw.trim().isEmpty) {
        _cache = <String, String>{};
        return _cache!;
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        _cache = {
          for (final e in decoded.entries)
            if (e.key is String &&
                e.value is String &&
                (e.value as String).trim().isNotEmpty)
              (e.key as String): (e.value as String).trim(),
        };
        return _cache!;
      }
    } catch (_) {
      // Corrupted local store: fail closed with empty map.
    }
    _cache = <String, String>{};
    return _cache!;
  }

  Future<void> _persist(Map<String, String> map) async {
    if (!_inMemory) {
      final store = secureStore;
      if (store != null) {
        await store.writeString(_prefKey, jsonEncode(map));
      } else {
        final prefs = await SharedPreferences.getInstance();
        if (!await prefs.setString(_prefKey, jsonEncode(map))) {
          throw StateError('Pairing key could not be saved');
        }
      }
    }
    _cache = Map<String, String>.from(map);
  }

  Future<String?> keyForOrigin(Uri base) async {
    final map = await _load();
    final key = map[originKey(base)];
    if (key == null || key.isEmpty) return null;
    return key;
  }

  Future<bool> hasKeyForOrigin(Uri base) async =>
      (await keyForOrigin(base)) != null;

  Future<void> saveKey(Uri base, String pairingKey) async {
    final trimmed = pairingKey.trim();
    if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return;
    final map = Map<String, String>.from(await _load());
    map[originKey(base)] = trimmed;
    await _persist(map);
  }

  Future<void> removeKey(Uri base) async {
    final map = Map<String, String>.from(await _load());
    if (map.remove(originKey(base)) != null) {
      await _persist(map);
    }
  }

  Future<void> clearAll() async {
    await _persist(<String, String>{});
  }

  @override
  String toString() => 'PairingKeyStore(count: ${_cache?.length ?? 0})';
}
