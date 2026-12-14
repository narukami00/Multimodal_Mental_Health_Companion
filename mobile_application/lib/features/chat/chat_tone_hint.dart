import '../../core/models/emotion_result.dart';

/// Only a bounded, tentative description of this new chat message may leave.
/// No free-form text, probabilities, camera input or historic readings.
String? chatToneHint(EmotionResult? reading, {required bool permitted}) {
  if (!permitted ||
      reading == null ||
      reading.origin != EmotionOrigin.chat ||
      !reading.modelVersion.startsWith('solace-edge04-') ||
      !const {'T', 'A', 'AT'}.contains(reading.pattern) ||
      reading.inContext ||
      !(reading.confidence?.isFinite ?? false) ||
      (reading.confidence ?? 0) < .65) {
    return null;
  }
  final tone = switch (reading.mood) {
    'low' => 'low',
    'tense' => 'tense',
    'calm' => 'calm',
    'upbeat' => 'upbeat',
    _ => null,
  };
  return tone;
}
