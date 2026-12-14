import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlcipher_flutter_libs/sqlcipher_flutter_libs.dart';
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

import '../core/models/chat_conversation_record.dart';
import '../core/models/chat_message_record.dart';
import '../core/models/session_record.dart';
import '../core/models/emotion_result.dart';
import '../data/contracts/repository_contracts.dart';
import 'secure_storage.dart';

typedef JsonMap = Map<String, dynamic>;

void _cipherLibrary() {
  if (Platform.isAndroid) {
    open.overrideFor(OperatingSystem.android, openCipherOnAndroid);
  }
}

void _unlock(sql.Database db, String key) {
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) {
    throw StateError('Invalid database key');
  }
  if (db.select('PRAGMA cipher_version').isEmpty) {
    throw StateError('SQLCipher unavailable');
  }
  db.execute("PRAGMA key = \"x'$key'\"");
  db.execute('PRAGMA temp_store=MEMORY');
  db.execute('PRAGMA foreign_keys=ON');
  db.execute('PRAGMA busy_timeout=5000');
  db.select('SELECT count(*) FROM sqlite_master');
}

QueryExecutor _writer(File file, String key) =>
    NativeDatabase.createInBackground(
      file,
      isolateSetup: _cipherLibrary,
      setup: (db) {
        _unlock(db, key);
        db.execute('PRAGMA journal_mode=WAL');
        db.execute('PRAGMA synchronous=FULL');
      },
    );

/// Encrypted SQLite. Drift owns the writer isolate. A read-only connection
/// serves small, indexed pages to the existing synchronous view models.
class HistoryDatabase extends GeneratedDatabase {
  HistoryDatabase._(super.executor, this._reader, this.file);
  final sql.Database _reader;
  final File? file;
  static const sessionsKey = 'sessions.records';
  static const chatsKey = 'solace_chat_conversations_v2';
  static const _keyName = 'history.v1.key';
  static HistoryDatabase? current;
  static Future<HistoryDatabase> openPhone(
    SecureKeyValueStore keys,
    SharedPreferences prefs,
  ) async {
    await applyWorkaroundToOpenSqlCipherOnOldAndroidVersions();
    _cipherLibrary();
    final directory = Directory(
      p.join((await getApplicationDocumentsDirectory()).path, 'secure_stores'),
    );
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, 'history.db'));
    var key = await keys.readString(_keyName);
    if (key == null) {
      if (await file.exists()) throw StateError('Missing history key');
      final random = Random.secure();
      key = List.generate(
        32,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      await keys.writeString(_keyName, key);
    }
    final reader = sql.sqlite3.open(file.path);
    HistoryDatabase? history;
    try {
      _unlock(reader, key);
      reader.execute('PRAGMA query_only=ON');
      history = HistoryDatabase._(_writer(file, key), reader, file);
      await history.migrateLegacy(keys, prefs);
      current = history;
      return history;
    } catch (_) {
      if (history != null) {
        await history.close();
      } else {
        reader.dispose();
      }
      rethrow;
    }
  }

  // Tests use a host SQLite handle without Android Keystore.
  factory HistoryDatabase.forTesting(sql.Database handle) => HistoryDatabase._(
    NativeDatabase.opened(handle, closeUnderlyingOnClose: false),
    handle,
    null,
  );
  @override
  int get schemaVersion => 1;
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      for (final statement in [
        'CREATE TABLE journal(id TEXT PRIMARY KEY, stamp INTEGER NOT NULL, body TEXT NOT NULL, summary TEXT NOT NULL)',
        'CREATE INDEX journal_date ON journal(stamp DESC,id)',
        'CREATE TABLE threads(id TEXT PRIMARY KEY, stamp INTEGER NOT NULL, header TEXT NOT NULL)',
        'CREATE INDEX thread_date ON threads(stamp DESC)',
        'CREATE TABLE turns(thread TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE, pos INTEGER NOT NULL, mid TEXT NOT NULL, stamp INTEGER NOT NULL, user INTEGER NOT NULL, voice INTEGER NOT NULL, audio TEXT, body TEXT NOT NULL, PRIMARY KEY(thread,pos))',
        'CREATE INDEX turns_date ON turns(thread,stamp)',
        'CREATE INDEX turns_mid ON turns(mid)',
        'CREATE INDEX turns_time ON turns(stamp,thread)',
        'CREATE INDEX turns_user ON turns(thread,user,pos)',
        'CREATE INDEX turns_voice ON turns(thread,voice)',
        'CREATE TABLE imported(version INTEGER PRIMARY KEY)',
      ]) {
        await customStatement(statement);
      }
    },
  );

  // Store only calendar, filter and reading status data in the index projection.
  String _summary(SessionRecord row) => jsonEncode({
    'id': row.id,
    'createdAt': row.createdAt.toIso8601String(),
    'mode': row.mode.name,
    if (row.isPrivate) 'private': true,
    if (row.awaitingRecording)
      'awaiting': {'audio': true, 'face': row.awaitingFace},
    'mood': row.mood,
    'effective': row.effectiveMood,
    'engine': row.engineMood,
    'source': row.moodProvenance.index,
    'hasReading': row.hasReading,
    'hasWords': row.hasWords,
    if (row.moodReview != null) 'moodReview': row.moodReview!.toMap(),
  });

  static const _insertTurn =
      'INSERT INTO turns(thread,pos,mid,stamp,user,voice,audio,body) VALUES(?,?,?,?,?,?,?,?)';
  List<Object?> _turn(String id, int index, ChatMessageRecord m, String body) =>
      [
        id,
        index,
        m.id,
        m.timestamp.microsecondsSinceEpoch,
        m.isUser ? 1 : 0,
        m.isVoice ? 1 : 0,
        m.localAudioPath,
        body,
      ];

  Future<void> migrateLegacy(
    SecureKeyValueStore keys,
    SharedPreferences prefs,
  ) async {
    if ((await customSelect('SELECT version FROM imported').get()).isEmpty) {
      // Read without auto-migrating preferences. Keep both original stores until
      // every record has round-tripped and the transaction has committed.
      final stored = await keys.readString(sessionsKey);
      final items = stored == null
          ? prefs.get(sessionsKey)
          : jsonDecode(stored);
      if (stored != null && items is! List) {
        throw const FormatException('Invalid journal archive');
      }
      final List entries = items is String
          ? jsonDecode(items) as List
          : items as List? ?? [];
      final chats =
          await keys.readString(chatsKey) ?? prefs.getString(chatsKey);
      if (stored != null &&
          prefs.containsKey(sessionsKey) &&
          jsonEncode(prefs.get(sessionsKey)) != jsonEncode(entries)) {
        throw StateError('Conflicting journal stores');
      }
      if (prefs.containsKey(chatsKey) && prefs.getString(chatsKey) != chats) {
        throw StateError('Conflicting chat stores');
      }
      await importRows(entries, chats == null ? [] : jsonDecode(chats) as List);
    }
    if (await keys.exists(sessionsKey) ||
        await keys.exists(chatsKey) ||
        prefs.containsKey(chatsKey) ||
        prefs.containsKey(sessionsKey)) {
      // Independently confirm visibility after COMMIT before retiring old stores.
      final check = _reader.select('PRAGMA quick_check');
      if (check.length != 1 ||
          check.single.values.first != 'ok' ||
          _reader.select('SELECT version FROM imported').isEmpty) {
        throw StateError('History verification failed');
      }
      await keys.remove(sessionsKey, legacyPreferences: prefs);
      await keys.remove(chatsKey, legacyPreferences: prefs);
    }
  }

  Future<void> importRows(List entries, List chats) => transaction(() async {
    if ((await customSelect('SELECT version FROM imported').get()).isNotEmpty) {
      return;
    }
    // Bound migration working memory even for multi-year chat archives.
    // No original is retired until all chunks have been compared and committed.
    const chunk = 128;
    for (int start = 0; start < entries.length; start += chunk) {
      final expected = <String, String>{};
      await batch((b) {
        for (final raw in entries.getRange(
          start,
          min(start + chunk, entries.length),
        )) {
          final body = raw is String ? raw : jsonEncode(raw);
          final session = SessionRecord.fromMap(jsonDecode(body) as JsonMap);
          if (session.id.isEmpty) {
            throw const FormatException('Missing journal ID');
          }
          expected[session.id] = body;
          b.customStatement('INSERT INTO journal VALUES(?,?,?,?)', [
            session.id,
            session.createdAt.microsecondsSinceEpoch,
            body,
            _summary(session),
          ]);
        }
      });
      final actual = await customSelect(
        'SELECT id,body FROM journal WHERE id IN (${List.filled(expected.length, '?').join(',')})',
        variables: expected.keys.map(Variable.withString).toList(),
      ).get();
      if (actual.length != expected.length ||
          actual.any(
            (r) => expected[r.read<String>('id')] != r.read<String>('body'),
          )) {
        throw StateError('Journal verification failed');
      }
    }
    for (final raw in chats) {
      final header = JsonMap.of(raw as JsonMap);
      final messages = header.remove('messages') as List;
      final thread = ChatConversationRecord.fromMap(header);
      if (thread.id.isEmpty) {
        throw const FormatException('Missing thread ID');
      }
      final encoded = jsonEncode(header);
      await customStatement('INSERT INTO threads VALUES(?,?,?)', [
        thread.id,
        thread.updatedAt.microsecondsSinceEpoch,
        encoded,
      ]);
      final row = await customSelect(
        'SELECT header FROM threads WHERE id=?',
        variables: [Variable.withString(thread.id)],
      ).getSingle();
      if (row.read<String>('header') != encoded) {
        throw StateError('Thread verification failed');
      }
      for (int start = 0; start < messages.length; start += chunk) {
        final end = min(start + chunk, messages.length);
        final expected = <String>[];
        await batch((b) {
          for (int i = start; i < end; i++) {
            final item = messages[i] as JsonMap;
            final body = jsonEncode(item);
            expected.add(body);
            b.customStatement(
              _insertTurn,
              _turn(thread.id, i, ChatMessageRecord.fromMap(item), body),
            );
          }
        });
        final actual = await customSelect(
          'SELECT body FROM turns WHERE thread=? AND pos>=? AND pos<? ORDER BY pos',
          variables: [
            Variable.withString(thread.id),
            Variable.withInt(start),
            Variable.withInt(end),
          ],
        ).get();
        if (actual.length != expected.length ||
            actual.indexed.any(
              (pair) => pair.$2.read<String>('body') != expected[pair.$1],
            )) {
          throw StateError('Message verification failed');
        }
      }
    }
    await customStatement('INSERT INTO imported VALUES(1)');
  });

  Future<Map<String, Object>> exportRows() => transaction(() async {
    final journals = await customSelect(
      'SELECT body FROM journal ORDER BY stamp DESC',
    ).get();
    final threads = await customSelect(
      'SELECT header FROM threads ORDER BY stamp DESC',
    ).get();
    final messages = <String, List<dynamic>>{};
    for (final row in await customSelect(
      'SELECT thread,body FROM turns ORDER BY thread,pos',
    ).get()) {
      (messages[row.read<String>('thread')] ??= []).add(
        jsonDecode(row.read<String>('body')),
      );
    }
    return {
      sessionsKey: journals.map((r) => r.read<String>('body')).toList(),
      chatsKey: jsonEncode([
        for (final r in threads)
          _withMessages(r.read<String>('header'), messages),
      ]),
    };
  });
  JsonMap _withMessages(String header, Map<String, List<dynamic>> messages) {
    final map = jsonDecode(header) as JsonMap;
    map['messages'] = messages[map['id']] ?? [];
    return map;
  }

  Future<void> save(SessionRecord session) => customStatement(
    'INSERT INTO journal VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET body=excluded.body, stamp=excluded.stamp,summary=excluded.summary',
    [
      session.id,
      session.createdAt.microsecondsSinceEpoch,
      jsonEncode(session.toMap()),
      _summary(session),
    ],
  );
  Future<void> deleteMany(Iterable<String> ids) => batch((b) {
    for (final id in ids) {
      b.customStatement('DELETE FROM journal WHERE id=?', [id]);
    }
  });
  Future<void> removeEntry(String id) => deleteMany([id]);

  Future<List<SessionRecord>> journals({
    DateTime? since,
    int? limit,
    int offset = 0,
  }) async {
    final rows = await customSelect(
      'SELECT body FROM journal WHERE stamp>=? ORDER BY stamp DESC,id LIMIT ? OFFSET ?',
      variables: [
        Variable.withInt(since?.microsecondsSinceEpoch ?? -8640000000000000000),
        Variable.withInt(limit ?? -1),
        Variable.withInt(offset),
      ],
    ).get();
    return rows
        .map(
          (r) => SessionRecord.fromMap(
            jsonDecode(r.read<String>('body')) as JsonMap,
          ),
        )
        .toList();
  }

  Future<List<SessionRecord>> listSessions() async {
    final rows = await customSelect(
      'SELECT summary FROM journal ORDER BY stamp DESC,id',
    ).get();
    final result = <SessionRecord>[];
    const size = 40;
    for (int start = 0; start < rows.length; start += size) {
      final maps = [
        for (final r in rows.getRange(start, min(start + size, rows.length)))
          jsonDecode(r.read<String>('summary')) as JsonMap,
      ];
      final page = _JournalPage(_reader, [
        for (final map in maps) map['id'] as String,
      ]);
      for (final map in maps) {
        result.add(_IndexedSession(SessionRecord.fromMap(map), map, page));
      }
    }
    return result;
  }

  Future<SessionRecord?> findById(String id) async {
    final row = await customSelect(
      'SELECT body FROM journal WHERE id=?',
      variables: [Variable.withString(id)],
    ).getSingleOrNull();
    return row == null
        ? null
        : SessionRecord.fromMap(
            jsonDecode(row.read<String>('body')) as JsonMap,
          );
  }

  // Daily activity needs only timestamps and direction, never the transcript.
  List<ChatConversationRecord> activityOn(DateTime day) {
    final from = DateTime(day.year, day.month, day.day);
    final until = DateTime(day.year, day.month, day.day + 1);
    final byThread = <String, List<ChatMessageRecord>>{};
    for (final row in _reader.select(
      'SELECT thread,stamp,user FROM turns WHERE stamp>=? AND stamp<?',
      [from.microsecondsSinceEpoch, until.microsecondsSinceEpoch],
    )) {
      (byThread[row['thread'] as String] ??= []).add(
        ChatMessageRecord(
          id: '',
          isUser: row['user'] == 1,
          text: '',
          timestamp: DateTime.fromMicrosecondsSinceEpoch(row['stamp'] as int),
        ),
      );
    }
    return [
      for (final e in byThread.entries)
        ChatConversationRecord(
          id: e.key,
          createdAt: from,
          updatedAt: from,
          title: '',
          messages: e.value,
        ),
    ];
  }

  String? ownerOf(String messageId) {
    final rows = _reader.select(
      'SELECT thread FROM turns WHERE mid=? AND user=1 LIMIT 1',
      [messageId],
    );
    return rows.isEmpty ? null : rows.first['thread'] as String;
  }

  Future<List<ChatConversationRecord>> conversations() async {
    final rows = await customSelect(
      'SELECT id,header,(SELECT count(*) FROM turns WHERE thread=threads.id) AS n, EXISTS(SELECT 1 FROM turns WHERE thread=threads.id AND user=1) AS spoken,EXISTS(SELECT 1 FROM turns WHERE thread=threads.id AND voice=1) AS voiced FROM threads ORDER BY stamp DESC',
    ).get();
    return [
      for (final row in rows)
        ChatConversationRecord.fromMap(
          jsonDecode(row.read<String>('header')) as JsonMap,
        ).copyWith(
          messages: StoredTurns(
            _reader,
            row.read<String>('id'),
            row.read<int>('n'),
            row.read<int>('spoken') == 1,
            row.read<int>('voiced') == 1,
          ),
        ),
    ];
  }

  Future<void> saveThread(
    ChatConversationRecord thread, {
    int? changedIndex,
    bool insertAll = false,
  }) => transaction(() async {
    final metadata = thread.copyWith(messages: const []).toMap()
      ..remove('messages');
    await customStatement(
      'INSERT INTO threads VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET stamp=excluded.stamp,header=excluded.header',
      [
        thread.id,
        thread.updatedAt.microsecondsSinceEpoch,
        jsonEncode(metadata),
      ],
    );
    if (!insertAll && changedIndex == null) return;
    await batch((b) {
      for (
        int i = insertAll ? 0 : changedIndex!;
        i < thread.messages.length;
        i++
      ) {
        final m = thread.messages[i];
        b.customStatement(
          '$_insertTurn ON CONFLICT(thread,pos) DO UPDATE SET mid=excluded.mid, stamp=excluded.stamp,user=excluded.user,voice=excluded.voice,audio=excluded.audio,body=excluded.body',
          _turn(thread.id, i, m, jsonEncode(m.toMap())),
        );
        if (!insertAll) break;
      }
    });
  });

  Future<void> deleteThread(String id) => transaction(() async {
    await customStatement('DELETE FROM turns WHERE thread=?', [id]);
    await customStatement('DELETE FROM threads WHERE id=?', [id]);
  });

  Future<Set<String>> audioPaths() async => {
    for (final row in await customSelect(
      'SELECT DISTINCT audio FROM turns WHERE audio IS NOT NULL',
    ).get())
      row.read<String>('audio'),
  };

  Future<Map<String, int>> sizes() async {
    final row = await customSelect(
      'SELECT (SELECT sum(length(CAST(body AS BLOB))) FROM journal) AS journals,(SELECT sum(length(CAST(body AS BLOB))) FROM turns) AS messages,(SELECT sum(length(CAST(header AS BLOB))) FROM threads) AS headers',
    ).getSingle();
    int count(String name) => row.readNullable<int>(name) ?? 0;
    return {
      'Journals and readings': count('journals'),
      'Conversations': count('messages') + count('headers'),
    };
  }

  @override
  Future<void> close() async {
    if (current == this) current = null;
    await super.close();
    _reader.dispose();
  }
}

class HistorySessions implements SessionRepository {
  HistorySessions(this.db);
  final HistoryDatabase db;
  @override
  Future<List<SessionRecord>> listSessions() => db.listSessions();
  @override
  Future<SessionRecord?> findById(String id) => db.findById(id);
  @override
  Future<void> save(SessionRecord session) => db.save(session);
  @override
  Future<void> delete(String id) => db.removeEntry(id);
  @override
  Future<void> deleteMany(Iterable<String> ids) => db.deleteMany(ids);
}

/// A bounded read-through window. The in-memory overlay holds pending edits
/// until the write transaction commits. Only the active page is decoded.
class StoredTurns extends ListBase<ChatMessageRecord> implements TurnIndex {
  StoredTurns(this.db, this.thread, this._length, this.hasUser, this.hasVoice);
  final sql.Database db;
  final String thread;
  int _length;
  @override
  bool hasUser;
  @override
  bool hasVoice;
  final _pending = <int, ChatMessageRecord>{};
  // Viewing the conversation picker must not keep one page per thread alive.
  static final _pages =
      Expando<LinkedHashMap<String, Map<int, ChatMessageRecord>>>();
  Map<int, ChatMessageRecord> get _page {
    final pages = _pages[db] ??= LinkedHashMap();
    final page = pages.remove(thread) ?? <int, ChatMessageRecord>{};
    pages[thread] = page;
    if (pages.length > 6) {
      pages.remove(pages.keys.first);
    }
    return page;
  }

  @override
  int get length => _length;
  @override
  set length(int value) => throw UnsupportedError('Use append');
  @override
  void operator []=(int i, ChatMessageRecord m) =>
      throw UnsupportedError('Use edit');
  void edit(int index, ChatMessageRecord m) {
    if (index == length) _length++;
    _pending[index] = m;
    hasUser = hasUser || m.isUser;
    hasVoice = hasVoice || m.isVoice;
  }

  void committed(int i, ChatMessageRecord m) {
    if (identical(_pending[i], m)) {
      _pending.remove(i);
      _page.remove(i);
    }
  }

  @override
  ChatMessageRecord operator [](int i) {
    RangeError.checkValidIndex(i, this);
    final page = _page;
    final hit = _pending[i] ?? page[i];
    if (hit != null) return hit;
    final start = i ~/ 50 * 50;
    page.clear();
    for (final row in db.select(
      'SELECT pos,body FROM turns WHERE thread=? AND pos>=? AND pos<?',
      [thread, start, start + 50],
    )) {
      page[row['pos'] as int] = ChatMessageRecord.fromMap(
        jsonDecode(row['body'] as String) as JsonMap,
      );
    }
    return page[i]!;
  }

  bool pendingMessage(String id) => _pending.values.any((m) => m.id == id);

  int findMessage(String id, {bool userOnly = false}) {
    for (final e in _pending.entries) {
      if (e.value.id == id && (!userOnly || e.value.isUser)) return e.key;
    }
    final result = db.select(
      'SELECT pos FROM turns WHERE mid=? AND thread=? AND user>=? LIMIT 1',
      [id, thread, userOnly ? 1 : 0],
    );
    return result.isEmpty ? -1 : result.first['pos'] as int;
  }

  @override
  Iterable<ChatMessageRecord> onDay(DateTime day) sync* {
    final from = DateTime(day.year, day.month, day.day);
    final until = DateTime(day.year, day.month, day.day + 1);
    for (final r in db.select(
      'SELECT pos,body FROM turns WHERE thread=? AND stamp>=? AND stamp<?',
      [thread, from.microsecondsSinceEpoch, until.microsecondsSinceEpoch],
    )) {
      if (!_pending.containsKey(r['pos'])) {
        yield ChatMessageRecord.fromMap(
          jsonDecode(r['body'] as String) as JsonMap,
        );
      }
    }
    for (final m in _pending.values) {
      if (!m.timestamp.isBefore(from) && m.timestamp.isBefore(until)) yield m;
    }
  }
}

/// Keep a bounded set of pages per connection. The projections remain
/// available to calendar and filter code without loading transcripts.
class _JournalPage {
  _JournalPage(this.db, this.ids);
  final sql.Database db;
  final List<String> ids;
  static final _cache =
      Expando<LinkedHashMap<_JournalPage, Map<String, SessionRecord>>>();
  SessionRecord? read(String id) {
    final pages = _cache[db] ??= LinkedHashMap();
    final existing = pages.remove(this);
    final rows =
        existing ??
        {
          for (final r in db.select(
            'SELECT id,body FROM journal WHERE id IN (${List.filled(ids.length, '?').join(',')})',
            ids,
          ))
            r['id'] as String: SessionRecord.fromMap(
              jsonDecode(r['body'] as String) as JsonMap,
            ),
        };
    pages[this] = rows;
    if (pages.length > 4) pages.remove(pages.keys.first);
    return rows[id];
  }
}

class _IndexedSession extends SessionRecord {
  _IndexedSession(SessionRecord header, JsonMap map, this.page)
    : engineMood = map['engine'] as String?,
      effectiveMood = map['effective'] as String?,
      moodProvenance = MoodProvenance.values[map['source'] as int],
      hasReading = map['hasReading'] as bool,
      hasWords = map['hasWords'] as bool,
      super(
        id: header.id,
        createdAt: header.createdAt,
        mode: header.mode,
        isPrivate: header.isPrivate,
        mood: header.mood,
        moodReview: header.moodReview,
        awaitingRecording: header.awaitingRecording,
        awaitingFace: header.awaitingFace,
      );
  final _JournalPage page;
  @override
  final String? effectiveMood;
  @override
  final String? engineMood;
  @override
  final MoodProvenance moodProvenance;
  @override
  final bool hasReading;
  @override
  final bool hasWords;
  @override
  String? get text => hasWords ? page.read(id)?.text : null;
  @override
  List<EmotionResult> get emotionResults =>
      page.read(id)?.emotionResults ?? const [];
  @override
  EmotionResult? get reading => hasReading ? page.read(id)?.reading : null;
}
