import 'dart:io';
import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/open.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:solace_mobile/services/history_database.dart';
import 'package:solace_mobile/services/data_ownership.dart';
import 'package:solace_mobile/domain/export/backup.dart';
import 'package:solace_mobile/services/secure_storage.dart';
import 'package:solace_mobile/services/storage_maintenance.dart';
import 'package:solace_mobile/core/models/chat_message_record.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/features/chat/chat_controller.dart';
import 'support/in_memory_test_cipher.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    open.overrideFor(
      OperatingSystem.windows,
      () => DynamicLibrary.open('winsqlite3.dll'),
    );
  }
  late Directory dir;
  late SharedPreferences prefs;
  late SecureKeyValueStore store;
  late HistoryDatabase db;
  final date = DateTime(2026, 12, 12);
  SessionRecord entry(String id) => SessionRecord(
    id: id,
    createdAt: date,
    mode: CaptureMode.text,
    isPrivate: true,
    text: 'My words',
  );
  ChatMessageRecord msg(int i) => ChatMessageRecord(
    id: 'm$i',
    isUser: i.isEven,
    text: 'line $i',
    timestamp: date,
  );
  final thread = {
    'id': 'c',
    'createdAt': date.toIso8601String(),
    'updatedAt': date.toIso8601String(),
    'title': 'old',
    'messages': List.generate(126, (i) => msg(i).toMap()),
  };
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    dir = await Directory.systemTemp.createTemp('solace_history_');
    store = SecureKeyValueStore(
      directoryProvider: () async => dir,
      cipher: InMemoryTestCipher(),
    );
    db = HistoryDatabase.forTesting(sqlite3.openInMemory());
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  test(
    'reopen keeps private entries local while backup includes public history',
    () async {
      await db.close();
      final path = '${dir.path}/history.sqlite';
      db = HistoryDatabase.forTesting(sqlite3.open(path));
      await store.writeStringList(HistoryDatabase.sessionsKey, [
        jsonEncode(entry('secret-id').toMap()),
        jsonEncode({...entry('shared-id').toMap(), 'private': false}),
      ]);
      await prefs.setString(HistoryDatabase.chatsKey, jsonEncode([thread]));
      await db.migrateLegacy(store, prefs);
      await db.close();
      db = HistoryDatabase.forTesting(sqlite3.open(path));
      await db.migrateLegacy(store, prefs);
      HistoryDatabase.current = db;
      expect(await db.listSessions(), hasLength(2));
      final backup = await DataOwnership(secureStore: store).backupText();
      expect(parseBackup(backup).backup, isNotNull);
      expect(backup, contains('shared-id'));
      expect(backup, contains('line 125'));
      expect(backup, isNot(contains('secret-id')));
      expect(backup, isNot(contains('history.v1.key')));
    },
  );
  test(
    'multi-page import preserves Unicode, old messages, activity and edits after reload',
    () async {
      final mixed = {
        ...thread,
        'messages': List.generate(
          271,
          (i) => msg(i).copyWith(text: 'দিন $i').toMap(),
        ),
      };
      await db.importRows(
        [for (int i = 0; i < 205; i++) jsonEncode(entry('e$i').toMap())],
        [mixed],
      );
      final sessions = await db.listSessions();
      expect(sessions, hasLength(205));
      for (final s in sessions) {
        expect(s.text, 'My words');
      }
      expect(sessions.first.toMap(), entry(sessions.first.id).toMap());
      expect(db.activityOn(date).single.messages, hasLength(271));
      expect(db.activityOn(date.add(const Duration(days: 1))), isEmpty);
      final conversation = (await db.conversations()).single;
      expect(conversation.messages[0].text, 'দিন 0');
      expect(conversation.messages.last.text, 'দিন 270');
      final chats = ChatController(preferences: prefs, history: db);
      await chats.load();
      await Future.wait([
        chats.addMessage(msg(271)),
        chats.addMessage(msg(272)),
      ]);
      final loaded = (await db.conversations()).single;
      expect(loaded.messages.length, 273);
      expect(loaded.messages[271].id, 'm271');
      expect(loaded.messages[272].id, 'm272');
      expect(db.ownerOf('m272'), 'c');
      expect(
        (jsonDecode((await db.exportRows())[HistoryDatabase.chatsKey] as String)
                as List)
            .single['messages'][200]['text'],
        'দিন 200',
      );
    },
  );
  test(
    'conflicting preference and encrypted histories are both retained',
    () async {
      await store.writeStringList(HistoryDatabase.sessionsKey, [
        jsonEncode(entry('a').toMap()),
      ]);
      await prefs.setStringList(HistoryDatabase.sessionsKey, [
        jsonEncode(entry('b').toMap()),
      ]);
      await expectLater(db.migrateLegacy(store, prefs), throwsStateError);
      expect(await store.exists(HistoryDatabase.sessionsKey), isTrue);
      expect(prefs.containsKey(HistoryDatabase.sessionsKey), isTrue);
      expect(await db.listSessions(), isEmpty);
    },
  );
  test(
    'migrates encrypted journals and preference chats once, preserving unknown fields and order',
    () async {
      final original = jsonEncode({
        ...entry('abc').toMap(),
        'extra': 'preserve',
      });
      await store.writeStringList(HistoryDatabase.sessionsKey, [original]);
      await prefs.setString(HistoryDatabase.chatsKey, jsonEncode([thread]));
      await db.migrateLegacy(store, prefs);
      expect((await db.listSessions()).single.isPrivate, isTrue);
      expect((await db.exportRows())[HistoryDatabase.sessionsKey], [original]);
      expect(prefs.containsKey(HistoryDatabase.chatsKey), isFalse);
      expect(await store.readString(HistoryDatabase.sessionsKey), isNull);
      final chats = ChatController(preferences: prefs, history: db);
      await chats.load();
      expect(chats.activeConversation!.messages.first.id, 'm0');
      expect(chats.activeConversation!.messages.last.id, 'm125');
      await chats.addMessage(msg(126));
      await chats.updateMessage('m3', msg(3).copyWith(text: 'changed'));
      await db.migrateLegacy(store, prefs);
      final conversation = (await db.conversations()).single;
      expect(conversation.messages, hasLength(127));
      expect(conversation.messages[3].text, 'changed');
      expect(conversation.messages[100].text, 'line 100');
      expect(conversation.messages.last.id, 'm126');
      await chats.deleteConversation('c');
      expect(await db.conversations(), isEmpty);
      expect((await db.customSelect('SELECT * FROM turns').get()), isEmpty);
    },
  );
  test(
    'duplicate IDs roll back without deleting the source and a retry succeeds',
    () async {
      final raw = jsonEncode(entry('dup').toMap());
      await prefs.setStringList(HistoryDatabase.sessionsKey, [raw, raw]);
      await expectLater(db.migrateLegacy(store, prefs), throwsA(anything));
      expect(prefs.getStringList(HistoryDatabase.sessionsKey), [raw, raw]);
      expect(await db.listSessions(), isEmpty);
      await prefs.setStringList(HistoryDatabase.sessionsKey, [raw]);
      await db.migrateLegacy(store, prefs);
      expect((await db.findById('dup'))!.text, 'My words');
    },
  );
  test('malformed encrypted data stays recoverable', () async {
    await store.writeStringList(HistoryDatabase.sessionsKey, ['{bad']);
    await expectLater(db.migrateLegacy(store, prefs), throwsFormatException);
    expect(await store.readStringList(HistoryDatabase.sessionsKey), ['{bad']);
  });
  test(
    'paged journals preserve pending flags, dates and private entries',
    () async {
      await db.importRows([], []);
      await db.save(entry('a'));
      await db.save(
        SessionRecord(
          id: 'b',
          createdAt: date.add(const Duration(days: 1)),
          mode: CaptureMode.video,
          awaitingRecording: true,
          awaitingFace: true,
        ),
      );
      expect((await db.journals(limit: 1)).single.awaitingFace, isTrue);
      expect((await db.journals(limit: 1, offset: 1)).single.isPrivate, isTrue);
      await db.deleteMany(['b']);
      expect((await db.listSessions()).single.id, 'a');
    },
  );
  test(
    'verified temporary recovers, overlapping writes finish in order',
    () async {
      final cipher = EncryptedFileStore(cipher: InMemoryTestCipher());
      final f = File('${dir.path}/key');
      await cipher.writeAtomic(f, Uint8List.fromList([7]));
      await f.rename('${f.path}.tmp');
      expect(await cipher.readDecrypted(f), [7]);
      await Future.wait([
        for (int i = 0; i < 12; i++)
          cipher.writeAtomic(f, Uint8List.fromList([i])),
      ]);
      expect(await cipher.readDecrypted(f), [11]);
    },
  );
  test(
    'oldest disposable audio goes first and no pending journal is removed',
    () async {
      final old = await File('${dir.path}/voice_1.wav').writeAsString('1234');
      await old.setLastModified(DateTime(2020));
      final recent = await File('${dir.path}/tts_2.wav').writeAsString('123');
      final pending = await File(
        '${dir.path}/journal.pcm',
      ).writeAsString('123');
      await StorageMaintenance.trim(dir, budget: 4);
      expect(await old.exists(), isFalse);
      expect(await recent.exists(), isTrue);
      await StorageMaintenance.trim(dir, budget: 0);
      expect(await recent.exists(), isFalse);
      expect(await pending.exists(), isTrue);
    },
  );
}
