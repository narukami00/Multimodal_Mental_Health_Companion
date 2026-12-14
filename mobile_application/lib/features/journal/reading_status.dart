import '../../services/edge_pack.dart';
import '../../core/models/consent.dart';
import '../../services/journal_analysis_client.dart';
import '../checkin/check_in_mode_page.dart';

/// Why an emotion reading could not be made, as far as the app can tell.
enum ReadingStatus {
  /// Nothing stands in the way: a reading that still failed was a one-off.
  ready,

  /// The person has not agreed to emotion reading.
  needsConsent,

  missingModels,
}

Future<ReadingStatus> readingStatus({
  JournalAnalysisClient? client,
  bool? consentGranted,
}) async {
  final granted =
      consentGranted ??
      CheckInModePage.consent?.isGranted(ConsentKey.emotionEstimate) ??
      true;
  if (!granted) return ReadingStatus.needsConsent;
  return EdgePack.instance.ready
      ? ReadingStatus.ready
      : ReadingStatus.missingModels;
}

String explainReadingStatus(ReadingStatus status) => switch (status) {
  ReadingStatus.needsConsent =>
    'Allow on-device readings in Permissions & privacy.',
  ReadingStatus.missingModels =>
    'Install the on-device models in Permissions & privacy.',
  ReadingStatus.ready => 'This phone could not read that entry. Try again.',
};

Future<String> explainNoReading({
  JournalAnalysisClient? client,
  bool? consentGranted,
}) async => explainReadingStatus(
  await readingStatus(client: client, consentGranted: consentGranted),
);
