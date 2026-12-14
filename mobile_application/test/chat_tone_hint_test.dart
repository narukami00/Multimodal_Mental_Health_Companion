import 'package:flutter_test/flutter_test.dart';
import 'package:solace_mobile/core/models/consent.dart';
import 'package:solace_mobile/core/models/emotion_result.dart';
import 'package:solace_mobile/data/repositories/in_memory_consent_repository.dart';
import 'package:solace_mobile/features/chat/chat_tone_hint.dart';
import 'package:solace_mobile/features/consent/consent_controller.dart';

void main() {
  EmotionResult sample({
    double score = .8,
    String pattern = 'T',
    bool contextual = false,
    String mood = 'calm',
    EmotionOrigin origin = EmotionOrigin.chat,
  }) => EmotionResult(
    sessionId: 'private-id',
    modality: EmotionModality.text,
    timestamp: DateTime.utc(2026),
    modelVersion: 'solace-edge04-$pattern',
    origin: origin,
    pattern: pattern,
    mood: mood,
    confidence: score,
    inContext: contextual,
  );

  test(
    'sharing requires its own grant and stays off after parent revocation',
    () async {
      final consent = ConsentController(
        repository: InMemoryConsentRepository(),
      );
      await consent.load();
      await consent.grant(ConsentKey.emotionEstimate);
      expect(consent.isGranted(ConsentKey.chatToneHint), isFalse);
      await consent.grant(ConsentKey.chatToneHint);
      expect(consent.isGranted(ConsentKey.chatToneHint), isTrue);
      await consent.revoke(ConsentKey.emotionEstimate);
      await consent.grant(ConsentKey.emotionEstimate);
      expect(consent.isGranted(ConsentKey.chatToneHint), isFalse);
    },
  );

  test('hint is only a tentative word from the new chat message', () {
    expect(chatToneHint(sample(), permitted: false), isNull);
    expect(chatToneHint(sample(pattern: 'AT'), permitted: true), 'calm');
    for (final value in [
      sample(score: .64),
      sample(score: double.nan),
      sample(pattern: 'ATV'),
      sample(contextual: true),
      sample(mood: 'neutral'),
      sample(mood: 'unexpected text'),
      sample(origin: EmotionOrigin.journal),
    ]) {
      expect(chatToneHint(value, permitted: true), isNull);
    }
  });
}
