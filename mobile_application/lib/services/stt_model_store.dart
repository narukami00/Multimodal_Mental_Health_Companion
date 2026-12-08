import 'dart:io';

import 'model_pack_store.dart';
import 'phone_transcriber.dart';

/// The on-phone speech model (Whisper `base.en`, about 153 MB).
///
/// Official files match `csukuangfj/sherpa-onnx-whisper-base.en` on Hugging Face byte-for-byte.
class SttModelStore extends ModelPackStore {
  SttModelStore({
    super.directory,
    super.serverBase,
    super.directFiles,
    super.tokenProvider,
    super.transportPolicy,
  }) : super(
         pack: 'stt',
         files: WhisperModelFiles.all,
         folderName: 'whisper-base.en',
         sizeMegabytes: approximateMegabytes,
       );

  /// Verified official Hugging Face URLs for Sherpa-ONNX Whisper `base.en` (int8).
  static final Map<String, DirectModelFile> officialDirectFiles = {
    WhisperModelFiles.encoderName: DirectModelFile(
      url: Uri.parse(
        'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-base.en/resolve/main/${WhisperModelFiles.encoderName}',
      ),
      size: 29120534,
    ),
    WhisperModelFiles.decoderName: DirectModelFile(
      url: Uri.parse(
        'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-base.en/resolve/main/${WhisperModelFiles.decoderName}',
      ),
      size: 130669978,
    ),
    WhisperModelFiles.tokensName: DirectModelFile(
      url: Uri.parse(
        'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-base.en/resolve/main/${WhisperModelFiles.tokensName}',
      ),
      size: 835554,
    ),
  };

  /// What the app tells the person the download costs.
  static const approximateMegabytes = 153;

  /// The model's files when it is fully installed, else null.
  Future<WhisperModelFiles?> installed() async {
    final path = await installedDirectory();
    return path == null ? null : WhisperModelFiles(path);
  }
}

/// The on-phone camera models (about 19 MB), for reading the face on the phone itself.
///
/// YuNet and MediaPipe Landmarker download directly from official Hugging Face / MediaPipe URLs;
/// Solace's custom dual-output `b0_fp32.onnx` (`logits` + `emb`) is fetched from the companion server.
class FaceModelStore extends ModelPackStore {
  FaceModelStore({
    super.directory,
    super.serverBase,
    super.directFiles,
    super.tokenProvider,
    super.transportPolicy,
  }) : super(
         pack: 'face',
         files: faceFileNames,
         folderName: 'face-v1',
         sizeMegabytes: approximateMegabytes,
       );

  static const encoderName = 'b0_fp32.onnx';
  static const detectorName = 'face_detection_yunet_2023mar.onnx';
  static const landmarkerName = 'face_landmarker.task';
  static const faceFileNames = [encoderName, detectorName, landmarkerName];

  /// Official public URLs for the stock detector and landmarker (custom `b0_fp32.onnx` stays on the companion server).
  static final Map<String, DirectModelFile> officialDirectFiles = {
    detectorName: DirectModelFile(
      url: Uri.parse(
        'https://huggingface.co/opencv/face_detection_yunet/resolve/main/$detectorName',
      ),
      size: 232589,
    ),
    landmarkerName: DirectModelFile(
      url: Uri.parse(
        'https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/$landmarkerName',
      ),
      size: 3758596,
    ),
  };

  /// What the app tells the person the download costs.
  static const approximateMegabytes = 19;

  String path(String directory, String name) => '$directory${Platform.pathSeparator}$name';
}
