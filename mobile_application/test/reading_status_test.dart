import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/features/journal/reading_status.dart';
import 'package:solace_mobile/services/edge_pack.dart';

void main() {
  test('readiness uses only permission and local installation', () async {
    final pack = EdgePack.instance;
    addTearDown(() => pack.directory = null);
    expect(
      await readingStatus(consentGranted: true),
      ReadingStatus.missingModels,
    );
    pack.directory = 'fake';
    expect(
      await readingStatus(consentGranted: false),
      ReadingStatus.needsConsent,
    );
    expect(await readingStatus(consentGranted: true), ReadingStatus.ready);
  });
}
