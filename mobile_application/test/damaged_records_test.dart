import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solace_mobile/core/models/session_input.dart';
import 'package:solace_mobile/core/models/session_record.dart';
import 'package:solace_mobile/data/repositories/shared_preferences_session_repository.dart';
import 'package:solace_mobile/domain/export/backup.dart';

void main() {
  group('SessionRecord.fromMap', () {
    test('a record with no valid date is rejected, not moved to today', () {
      expect(
        () => SessionRecord.fromMap({'id': 'a', 'createdAt': 'not a date', 'mode': 'text'}),
        throwsFormatException,
      );
      expect(() => SessionRecord.fromMap({'id': 'a', 'mode': 'text'}), throwsFormatException);
    });

    test('a record with a valid date still parses', () {
      final record = SessionRecord.fromMap({
        'id': 'a',
        'createdAt': '2026-03-08T09:00:00.000',
        'mode': 'text',
        'text': 'hello',
      });
      expect(record.createdAt, DateTime(2026, 3, 8, 9));
      expect(record.text, 'hello');
    });
  });

  group('backup session records', () {
    String backupWith(List<String> sessions) => buildBackup(
          preferences: {'sessions.records': sessions},
          createdAt: DateTime(2026, 3, 9),
        );

    test('one damaged entry travels with the copy (hidden, as on the old phone)', () {
      final text = backupWith([
        jsonEncode({'id': 'good', 'createdAt': '2026-03-01T10:00:00.000', 'mode': 'text'}),
        jsonEncode({'id': 'bad', 'createdAt': 'nonsense', 'mode': 'text'}),
      ]);
      expect(parseBackup(text).isOk, isTrue);
    });

    test('a copy where no saved entry can be read is refused as a whole', () {
      final text = backupWith([
        jsonEncode({'id': 'bad', 'createdAt': 'nonsense', 'mode': 'text'}),
        'not json at all',
      ]);
      final result = parseBackup(text);
      expect(result.isOk, isFalse);
      expect(result.problem, BackupProblem.damaged);
    });

    test('a backup whose saved entries all parse is accepted', () {
      final text = backupWith([
        jsonEncode({'id': 'good', 'createdAt': '2026-03-01T10:00:00.000', 'mode': 'text'}),
      ]);
      expect(parseBackup(text).isOk, isTrue);
      expect(sessionRecordsAreValid(parseBackup(text).backup!.entries), isTrue);
    });
  });

  test('a damaged saved entry is hidden, but saving or deleting another entry keeps it', () async {
    final damaged = jsonEncode({'id': 'bad', 'createdAt': 'nonsense', 'mode': 'text'});
    SharedPreferences.setMockInitialValues({
      'sessions.records': [
        jsonEncode({'id': 'good', 'createdAt': '2026-03-01T10:00:00.000', 'mode': 'text', 'text': 'hi'}),
        damaged,
      ],
    });
    final prefs = await SharedPreferences.getInstance();
    final repository = SharedPreferencesSessionRepository(prefs);
    expect((await repository.listSessions()).map((s) => s.id), ['good']);

    await repository.save(SessionRecord(id: 'new', createdAt: DateTime(2026, 3, 2), mode: CaptureMode.text));
    await repository.delete('good');
    expect((await repository.listSessions()).map((s) => s.id), ['new']);
    expect(prefs.getStringList('sessions.records'), contains(damaged));
  });
}
