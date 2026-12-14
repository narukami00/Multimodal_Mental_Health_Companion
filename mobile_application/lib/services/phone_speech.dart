import 'edge_pack.dart';
import 'face_reader.dart';
import 'phone_transcriber.dart';
import 'stt_model_store.dart';

/// The app-wide on-phone camera models (reading the face on the phone), set once in `main.dart`.
class PhoneFace {
  PhoneFace._();

  static FaceModelStore store = FaceModelStore();

  /// The reader that runs the on-phone pipeline (loaded only when it is going to be used).
  static FaceReader reader = FaceReader();

  static Future<String?> directoryForPhoneReading() async {
    return EdgePack.instance.directory;
  }
}

/// The app-wide on-phone speech model, set once in `main.dart` (the same pattern as `KeepMoment`), so any page
/// can ask for "the phone's transcriber, if the model is installed" without being handed it.
class PhoneSpeech {
  PhoneSpeech._();

  static SttModelStore store = SttModelStore(
    directFiles: SttModelStore.officialDirectFiles,
  );

  /// A transcriber when the model is fully installed, else null.
  static Future<PhoneTranscriber?> transcriber() async {
    final dir = EdgePack.instance.directory;
    if (dir != null) {
      return PhoneTranscriber(files: WhisperModelFiles(dir), threads: 2);
    }
    // Preserve previously installed standalone Whisper for transcription only.
    final files = await store.installed();
    return files == null ? null : PhoneTranscriber(files: files, threads: 2);
  }
}
