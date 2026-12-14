import '../../core/models/emotion_result.dart';
import '../../core/models/session_input.dart';
import '../../data/contracts/provider_contracts.dart';
import '../../services/journal_analysis_client.dart';

/// On-device estimates for consenting users. Missing models leave entries unread.
class LocalEmotionAnalyzer implements EmotionAnalyzer {
  LocalEmotionAnalyzer({required this.client, required this.consentGranted});

  final JournalAnalysisClient client;

  /// Whether the person agreed to their entries being read for emotion (the voice-and-text consent).
  final bool Function() consentGranted;

  @override
  Future<List<EmotionResult>> analyze(SessionInput input) async {
    final text = input.text?.trim() ?? '';
    if (text.isEmpty || !consentGranted()) return const [];
    final analysis = await client.analyzeText(input.sessionId, text);
    if (analysis == null) return const [];
    return analysis.toResults(sessionId: input.sessionId);
  }
}
