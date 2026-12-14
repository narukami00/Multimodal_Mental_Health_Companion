import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'storage_maintenance.dart';

import 'companion_websocket_service.dart';
import 'pcm_audio_recorder_service.dart';

/// Manages incoming streaming binary audio from the Solace companion server (Phase 6),
/// builds PCM/WAV buffers, handles live audio playback with smooth cancellation (fade-out),
/// and exposes reactive streams for amplitude and playback state.
class TtsPlaybackService {
  TtsPlaybackService({
    required CompanionWebSocketService webSocketService,
    AudioPlayer? audioPlayer,
    this.isMock = false,
  }) : _wsService = webSocketService,
       _audioPlayer = audioPlayer {
    if (audioPlayer != null) _attachPlayer(audioPlayer);
    _initSubscriptions();
  }

  static bool get _isTestEnv =>
      Platform.environment.containsKey('FLUTTER_TEST');

  /// Configures clean, high-fidelity media playback through the main loudspeaker
  /// in both chat mode and call mode. Avoids telephony DSP filtering and earpiece routing.
  void _configureAudioContext() {
    final context = AudioContext(
      android: const AudioContextAndroid(
        isSpeakerphoneOn: true,
        stayAwake: true,
        contentType: AndroidContentType.music,
        usageType: AndroidUsageType.media,
        audioFocus: AndroidAudioFocus.gainTransient,
        audioMode: AndroidAudioMode.normal,
      ),
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.playback,
        options: const {AVAudioSessionOptions.mixWithOthers},
      ),
    );
    unawaited(AudioPlayer.global.setAudioContext(context));
    final player = _audioPlayer;
    if (player != null) unawaited(player.setAudioContext(context));
  }

  final bool isMock;
  final CompanionWebSocketService _wsService;
  AudioPlayer? _audioPlayer;
  bool _disposed = false;

  // Text-only chats need the stream listeners but no native player or audio
  // session. Attach once, just before the first actual playback.
  AudioPlayer? _playerForPlayback() {
    if (_disposed) return null;
    if (_audioPlayer != null || isMock || _isTestEnv) return _audioPlayer;
    final player = AudioPlayer();
    _audioPlayer = player;
    _attachPlayer(player);
    return player;
  }

  void _attachPlayer(AudioPlayer player) {
    if (!_isTestEnv) _configureAudioContext();
    _playerCompleteSub = player.onPlayerComplete.listen((_) {
      _onSegmentPlaybackComplete();
    });
  }

  StreamSubscription<Map<String, dynamic>>? _ttsStartSub;
  StreamSubscription<Map<String, dynamic>>? _ttsEndSub;
  StreamSubscription<Map<String, dynamic>>? _ttsSegmentSub;
  StreamSubscription<Uint8List>? _binaryAudioSub;
  StreamSubscription<void>? _playerCompleteSub;

  int? _activeStreamId;
  String? _activeUtteranceId;
  int _activeSampleRate = 24000;
  String? _activeVoiceId;

  final BytesBuilder _currentSegmentPcm = BytesBuilder(copy: false);
  final BytesBuilder _fullUtterancePcm = BytesBuilder(copy: false);

  /// Raw PCM of clauses that have arrived and are waiting their turn.
  final List<Uint8List> _playbackQueue = [];

  String? _lastGeneratedAudioPath;
  String? _activePlayingPath;

  bool _isPlaying = false;
  bool _isPlayerActive = false;
  bool _isReceivingStream = false;
  double _currentAmplitude = 0.0;

  bool get isPlaying => _isPlaying;
  bool get isReceivingStream => _isReceivingStream;
  int? get activeStreamId => _activeStreamId;
  String? get activeUtteranceId => _activeUtteranceId;
  String? get lastGeneratedAudioPath => _lastGeneratedAudioPath;
  String? get activePlayingPath => _activePlayingPath;
  double get currentAmplitude => _currentAmplitude;

  final _playingController = StreamController<bool>.broadcast();
  Stream<bool> get playingStream => _playingController.stream;

  final _amplitudeController = StreamController<double>.broadcast();
  Stream<double> get amplitudeStream => _amplitudeController.stream;

  final _audioReadyController =
      StreamController<Map<String, String>>.broadcast();
  Stream<Map<String, String>> get audioReadyStream =>
      _audioReadyController.stream;

  void _initSubscriptions() {
    _ttsStartSub = _wsService.ttsStartStream.listen(_onTtsStart);
    _ttsEndSub = _wsService.ttsEndStream.listen(_onTtsEnd);
    _ttsSegmentSub = _wsService.ttsSegmentStream.listen(_onTtsSegment);
    _binaryAudioSub = _wsService.binaryAudioStream.listen(_onBinaryFrame);
  }

  void _setPlaying(bool val) {
    if (_isPlaying != val) {
      _isPlaying = val;
      if (!_playingController.isClosed) {
        _playingController.add(val);
      }
    }
  }

  void _onTtsStart(Map<String, dynamic> data) {
    _activeUtteranceId = data['utterance_id'] as String?;
    _activeStreamId = data['audio_stream_id'] as int?;
    _activeSampleRate = data['sample_rate'] as int? ?? 24000;
    _activeVoiceId = data['voice_id'] as String? ?? 'af_bella';

    _currentSegmentPcm.clear();
    _fullUtterancePcm.clear();
    _playbackQueue.clear();
    _isReceivingStream = true;
    debugPrint(
      '[TtsPlayback] Started stream $_activeStreamId (utterance: $_activeUtteranceId, sr: $_activeSampleRate, voice: $_activeVoiceId)',
    );
  }

  void _onBinaryFrame(Uint8List frame) {
    if (frame.length < 8) return;

    final header = ByteData.sublistView(frame);
    final streamId = header.getUint32(0, Endian.little);
    final seq = header.getUint32(4, Endian.little);

    // Stale frame from previously cancelled utterance -> drop cleanly!
    if (_activeStreamId != null && streamId != _activeStreamId) {
      return;
    }

    final pcmPayload = frame.sublist(8);
    _currentSegmentPcm.add(pcmPayload);
    _fullUtterancePcm.add(pcmPayload);

    // Compute RMS amplitude for fluid orb or animated equalizer
    final amp = _computePcmRms(pcmPayload);
    _currentAmplitude = amp;
    if (!_amplitudeController.isClosed) {
      _amplitudeController.add(amp);
    }

    if (seq % 10 == 0) {
      debugPrint(
        '[TtsPlayback] Frame #$seq for stream $streamId (seg ${_currentSegmentPcm.length} B, total ${_fullUtterancePcm.length} B, amp: ${amp.toStringAsFixed(2)})',
      );
    }
  }

  void _onTtsSegment(Map<String, dynamic> data) {
    final streamId = data['audio_stream_id'] as int?;
    final state = data['state'] as String?;
    if (_activeStreamId != null &&
        streamId != null &&
        streamId != _activeStreamId) {
      return;
    }

    if (state == 'ended') {
      final segPcm = _currentSegmentPcm.toBytes();
      _currentSegmentPcm.clear();
      if (segPcm.isNotEmpty) _enqueueSegment(segPcm);
    }
  }

  void _enqueueSegment(Uint8List pcm) {
    _playbackQueue.add(pcm);
    if (!_isPlayerActive) {
      _playNextSegment();
    }
  }

  /// Everything queued right now, as one clip. The server sends clauses as fast
  /// as it makes them, so by the time one clip ends the next few are usually
  /// here: playing them as one removes a stop-and-start between every clause.
  Uint8List _takeQueuedAudio() {
    if (_playbackQueue.length == 1) return _playbackQueue.removeAt(0);
    final all = BytesBuilder(copy: false);
    for (final pcm in _playbackQueue) {
      all.add(pcm);
    }
    _playbackQueue.clear();
    return all.takeBytes();
  }

  Future<void> _playNextSegment() async {
    if (_playbackQueue.isEmpty) {
      _isPlayerActive = false;
      if (!_isReceivingStream) {
        _setPlaying(false);
        _currentAmplitude = 0.0;
        if (!_amplitudeController.isClosed) {
          _amplitudeController.add(0.0);
        }
      }
      return;
    }

    final pcm = _takeQueuedAudio();
    final nextWav = PcmAudioRecorderService.createWav(
      pcm,
      sampleRate: _activeSampleRate,
      channels: 1,
      bitsPerSample: 16,
    );
    _isPlayerActive = true;
    _setPlaying(true);

    try {
      final player = _playerForPlayback();
      if (player != null) {
        // No stop() / setVolume() here: a clip that finished on its own leaves the
        // player ready, and each of those calls is a platform round trip that
        // would land in the middle of the speech. stopVoice() restores the
        // volume itself after a fade.
        debugPrint(
          '[TtsPlayback] Playing ${nextWav.length} bytes '
          '(${pcm.length * 1000 ~/ (_activeSampleRate * 2)} ms)',
        );
        await player.play(BytesSource(nextWav));
      } else {
        // In mock / test environment, immediately proceed
        _isPlayerActive = false;
        if (_playbackQueue.isEmpty && !_isReceivingStream) {
          _setPlaying(false);
        }
      }
    } catch (e) {
      debugPrint('[TtsPlayback] Segment playback error: $e');
      _isPlayerActive = false;
      _playNextSegment();
    }
  }

  void _onSegmentPlaybackComplete() {
    _isPlayerActive = false;
    _playNextSegment();
  }

  Future<void> _onTtsEnd(Map<String, dynamic> data) async {
    _isReceivingStream = false;
    final streamId = data['audio_stream_id'] as int?;
    final cancelled = data['cancelled'] as bool? ?? false;

    if (_activeStreamId != null &&
        streamId != null &&
        streamId != _activeStreamId) {
      return;
    }

    if (cancelled) {
      debugPrint(
        '[TtsPlayback] TTS stream $streamId cancelled by server/client.',
      );
      _playbackQueue.clear();
      _currentSegmentPcm.clear();
      _fullUtterancePcm.clear();
      await stopVoice(fadeMs: 25);
      return;
    }

    // Flush any leftover pcm in current segment buffer
    final leftover = _currentSegmentPcm.toBytes();
    _currentSegmentPcm.clear();
    if (leftover.isNotEmpty) _enqueueSegment(leftover);

    final fullPcm = _fullUtterancePcm.toBytes();
    if (fullPcm.isNotEmpty) {
      try {
        final wavData = PcmAudioRecorderService.createWav(
          fullPcm,
          sampleRate: _activeSampleRate,
          channels: 1,
          bitsPerSample: 16,
        );

        final path = await StorageMaintenance.cache('tts', wavData);
        _lastGeneratedAudioPath = path;
        if (_activeUtteranceId != null && !_audioReadyController.isClosed) {
          _audioReadyController.add({
            'utterance_id': _activeUtteranceId!,
            'audio_path': path,
          });
        }
      } catch (err) {
        debugPrint('[TtsPlayback] Notice: could not cache WAV to disk: $err');
      }
    }

    if (_playbackQueue.isEmpty && !_isPlayerActive) {
      _setPlaying(false);
      _currentAmplitude = 0.0;
      if (!_amplitudeController.isClosed) {
        _amplitudeController.add(0.0);
      }
    }
  }

  /// Cancels voice playback immediately with a smooth 25ms fade-out to prevent clicks/pops,
  /// and sends a `speech.cancel` envelope to the companion server.
  Future<void> cancelVoice({
    String? utteranceId,
    String reason = 'user_tapped_cancel_voice',
  }) async {
    final uttId = utteranceId ?? _activeUtteranceId;
    _activeStreamId = null;
    _activeUtteranceId = null;
    _activePlayingPath = null;
    _isReceivingStream = false;
    _isPlayerActive = false;
    _playbackQueue.clear();
    _currentSegmentPcm.clear();
    _fullUtterancePcm.clear();

    await stopVoice(fadeMs: 25);

    // Notify backend to halt TTS worker without terminating LLM text stream
    _wsService.sendSpeechCancel(
      utteranceId: uttId,
      cancelTts: true,
      cancelLlm: false,
      reason: reason,
    );
  }

  /// Stops current audio playback with optional smooth fade-out.
  Future<void> stopVoice({int fadeMs = 25}) async {
    _activePlayingPath = null;
    _playbackQueue.clear();
    _isPlayerActive = false;
    if (_isPlaying) {
      try {
        final player = _audioPlayer;
        if (player != null) {
          if (fadeMs > 0) {
            // Rapid volume ramp down
            await player.setVolume(0.0);
            await Future<void>.delayed(Duration(milliseconds: fadeMs));
          }
          await player.stop();
          await player.setVolume(1.0);
        }
      } catch (e) {
        debugPrint('[TtsPlayback] Error stopping player: $e');
      }
    }
    _setPlaying(false);
    _currentAmplitude = 0.0;
    if (!_amplitudeController.isClosed) {
      _amplitudeController.add(0.0);
    }
  }

  /// Replays audio from a local WAV file path.
  Future<void> playAudioFile(String path, {String? utteranceId}) async {
    final file = File(path);
    if (!file.existsSync() && !isMock && !_isTestEnv) return;
    try {
      await stopVoice();
      _activeUtteranceId = utteranceId;
      _activePlayingPath = path;
      if (_disposed) return;
      final player = _playerForPlayback();
      if (player != null) {
        await player.play(DeviceFileSource(path));
      }
      _isPlayerActive = true;
      _setPlaying(true);
    } catch (e) {
      _isPlayerActive = false;
      debugPrint('[TtsPlayback] Error replaying audio file: $e');
    }
  }

  double _computePcmRms(Uint8List pcm16Bytes) {
    if (pcm16Bytes.length < 2) return 0.0;
    final byteData = ByteData.sublistView(pcm16Bytes);
    final count = pcm16Bytes.length ~/ 2;
    var sumSquares = 0.0;
    for (var i = 0; i < count; i++) {
      final sample = byteData.getInt16(i * 2, Endian.little);
      final norm = sample / 32768.0;
      sumSquares += norm * norm;
    }
    final rms = math.sqrt(sumSquares / count);
    return (rms * 2.8).clamp(0.0, 1.0);
  }

  void dispose() {
    _disposed = true;
    _ttsStartSub?.cancel();
    _ttsEndSub?.cancel();
    _ttsSegmentSub?.cancel();
    _binaryAudioSub?.cancel();
    _playerCompleteSub?.cancel();
    _audioPlayer?.dispose();
    _playingController.close();
    _amplitudeController.close();
    _audioReadyController.close();
  }
}
