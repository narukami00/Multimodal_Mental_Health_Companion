import '../../domain/chat/conversation_summary.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/companion_server_config.dart';
import '../../core/models/chat_message_record.dart';
import '../../core/models/emotion_result.dart';
import '../../core/models/journal_chat_seed.dart';
import '../../core/models/memory_moment.dart';
import '../../domain/memory/moment_entry.dart';
import '../memory/keep_moment.dart';
import '../../core/models/safety_assessment.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/page_back_button.dart';
import '../../services/companion_websocket_service.dart';
import '../../services/journal_analysis_client.dart';
import '../../services/pcm_audio_recorder_service.dart';
import '../../services/phone_speech.dart';
import '../../services/phone_transcriber.dart';
import '../../services/tts_playback_service.dart';
import '../call/call_page.dart';
import '../consent/emotion_consent_sheets.dart';
import '../profile/permissions_page.dart';
import '../profile/profile_controller.dart';
import '../safety/safety_controller.dart';
import '../safety/support_resources_page.dart';
import '../../domain/personalization/personal_calibration.dart';
import 'chat_controller.dart';
import 'chat_side_panel.dart';
import 'conversation_breakdown_page.dart';
import '../../domain/chat/conversation_search.dart';
import 'connection_sheet.dart';
import 'highlighted_text.dart';
import 'message_reading_popover.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({
    required this.safetyController,
    this.profileController,
    this.chatController,
    this.initialMessages,
    this.webSocketService,
    this.audioRecorderService,
    this.ttsPlaybackService,
    this.autoConnect = true,
    this.customStarters,
    this.initialDraft,
    this.seedContext,
    this.journalSeed,
    this.transcriberFor,
    super.key,
  });

  final SafetyController safetyController;
  final ProfileController? profileController;
  final ChatController? chatController;
  final List<ChatMessageRecord>? initialMessages;
  final CompanionWebSocketService? webSocketService;
  final PcmAudioRecorderService? audioRecorderService;
  final TtsPlaybackService? ttsPlaybackService;
  final bool autoConnect;

  /// Optional explicit welcome starter chips (e.g. when launched from a home check-in).
  final List<String>? customStarters;

  /// Optional pre-filled composer text when opening the chat screen.
  final String? initialDraft;

  /// Optional one-turn handoff context sent on `session.configure` (e.g. from Home check-in or Insights).
  final String? seedContext;

  /// Optional journal entry the user explicitly chose to "Chat about", where Sol opens first.
  final JournalChatSeed? journalSeed;

  /// Injectable (tests): returns the on-device speech transcriber when installed.
  final Future<PhoneTranscriber?> Function()? transcriberFor;

  /// The moments the person chose to keep, shown on the conversation breakdown. Set once in main.dart.
  static List<MemoryMoment> Function()? keptMoments;

  /// Current on-device personalization summary used to tailor empty-state starter chips. Set once in main.dart.
  static PersonalPatternProfile? Function()? personalization;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

const List<double> _mockSpeechWaveform = [
  0.15,
  0.28,
  0.58,
  0.84,
  0.66,
  0.38,
  0.20,
  0.44,
  0.80,
  0.96,
  0.72,
  0.36,
  0.18,
  0.28,
  0.62,
  0.88,
  0.70,
  0.48,
  0.22,
  0.38,
  0.65,
  0.50,
  0.28,
  0.15,
];

class _Msg {
  const _Msg(
    this.isUser,
    this.text,
    this.time, {
    this.id,
    this.isVoice = false,
    this.voiceDuration = '0:00',
    this.isStreaming = false,
    this.localAudioPath,
    this.waveform,
    this.turnId,
    this.transcription,
    this.utteranceId,
    this.audioPath,
  });

  final String? id;
  final bool isUser;
  final String text;
  final String time;
  final bool isVoice;
  final String voiceDuration;
  final bool isStreaming;
  final String? localAudioPath;
  final List<double>? waveform;
  final String? turnId;
  final String? transcription;
  final String? utteranceId;
  final String? audioPath;

  static _Msg fromRecord(ChatMessageRecord r) {
    var h = r.timestamp.hour % 12;
    if (h == 0) h = 12;
    final m = r.timestamp.minute.toString().padLeft(2, '0');
    final timeStr = '$h:$m ${r.timestamp.hour >= 12 ? 'PM' : 'AM'}';
    return _Msg(
      r.isUser,
      r.text,
      timeStr,
      id: r.id,
      isVoice: r.isVoice,
      voiceDuration: r.voiceDuration,
      isStreaming: false,
      localAudioPath: r.localAudioPath,
      waveform: r.waveform,
      turnId: r.turnId,
      transcription: r.transcription,
      audioPath: r.localAudioPath,
    );
  }

  ChatMessageRecord toRecord() {
    return ChatMessageRecord(
      id: id ?? 'msg_${DateTime.now().microsecondsSinceEpoch}',
      isUser: isUser,
      text: text,
      timestamp: DateTime.now(),
      isVoice: isVoice,
      voiceDuration: voiceDuration,
      localAudioPath: localAudioPath ?? audioPath,
      waveform: waveform,
      turnId: turnId,
      transcription: transcription,
    );
  }
}

const _bubbleInk = Color(0xFF46382A);
const _faint = Color(0xFFB7A98F);
const _amber = Color(0xFFFFB534);
const _coral = Color(0xFFFF7F50);
const _surface = Color(0xFFFFFDF4);

class _ChatPageState extends State<ChatPage> with WidgetsBindingObserver {
  static const _initialChips = defaultChatStarters;

  List<String> _welcomeStarters() {
    final custom = widget.customStarters;
    if (custom != null && custom.isNotEmpty) {
      return custom;
    }
    return personalChatStarters(
      profile: ChatPage.personalization?.call(),
      fallback: _initialChips,
    );
  }

  late List<String> _chips = _welcomeStarters();

  static const _replies = [
    "I hear you. You don't have to have it figured out to say it out loud — what part feels loudest right now?",
    'Thank you for trusting me with that. What would feel even slightly lighter right now?',
    "That's a very human thing to feel. Where does your mind go when it's quiet?",
    'I\u2019m glad you said it. We can stay with this as long as you need.',
  ];

  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  var _messages = <_Msg>[];
  var _replyIndex = 0;

  var _isRecording = false;
  var _isLocked = false;
  var _recordingSeconds = 0;
  Timer? _recordingTimer;
  var _dragOffset = 0.0;
  var _cancelTriggered = false;

  late final ChatController _chatController;
  late final bool _ownsChatController;

  late final CompanionWebSocketService _wsService;
  StreamSubscription<CompanionConnectionStatus>? _wsStatusSub;
  StreamSubscription<int>? _wsLatencySub;
  StreamSubscription<Map<String, dynamic>>? _wsStartSub;
  StreamSubscription<Map<String, dynamic>>? _wsChunkSub;
  StreamSubscription<Map<String, dynamic>>? _wsDoneSub;
  StreamSubscription<Map<String, dynamic>>? _wsEmotionSub;

  late final PcmAudioRecorderService _audioRecorder;
  StreamSubscription<Uint8List>? _audioFrameSub;
  StreamSubscription<double>? _amplitudeSub;
  StreamSubscription<Map<String, dynamic>>? _wsAudioReceivedSub;
  StreamSubscription<Map<String, dynamic>>? _wsTranscriptFinalSub;
  StreamSubscription<Map<String, dynamic>>? _wsTranscriptFailedSub;

  final List<Uint8List> _recordedAudioChunks = [];
  bool _localOnlyVoiceRecording = false;
  PhoneTranscriber? _activeLocalTranscriber;
  bool _isTranscribingLocalVoice = false;
  String? _transcribingTurnId;
  bool _awaitingSolReply = false;
  bool _offlineBannerDismissed = false;
  bool _journalOpenerSent = false;
  bool _journalOpenerDispatching = false;
  bool _journalOpenerBlockedBySafety = false;
  bool _journalOpenerFailed = false;
  bool _journalSeedDismissed = false;
  double _currentAmplitude = 0.0;

  bool get _showJournalSeed =>
      widget.journalSeed != null && !_journalSeedDismissed;

  bool get _journalOpenerPending =>
      _showJournalSeed &&
      !_journalOpenerSent &&
      !_journalOpenerBlockedBySafety &&
      _messages.isEmpty;
  String? _activeAudioTurnId;
  Offset? _pointerDownPos;
  DateTime? _pointerDownTime;

  late final TtsPlaybackService _ttsPlayback;
  StreamSubscription<bool>? _ttsPlayingSub;
  StreamSubscription<Map<String, String>>? _ttsAudioReadySub;

  bool _ttsEnabled = true;
  bool _localOnlyTts = true;
  String _selectedVoiceId = 'af_bella';
  double _ttsSpeed = 0.96;

  CompanionConnectionStatus _wsStatus = CompanionConnectionStatus.disconnected;
  int? _lastLatencyMs;
  void Function(void Function())? _modalSetState;

  /// True while [CallPage] owns the shared socket: it records the call's
  /// turns itself, so this page must not record them a second time.
  var _callActive = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wsService = widget.webSocketService ?? CompanionWebSocketService();
    _audioRecorder = widget.audioRecorderService ?? PcmAudioRecorderService();
    _ttsPlayback =
        widget.ttsPlaybackService ??
        TtsPlaybackService(webSocketService: _wsService);
    _wsStatus = _wsService.status;
    _lastLatencyMs = _wsService.lastLatencyMs;

    _ttsPlayingSub = _ttsPlayback.playingStream.listen((_) {
      if (mounted) setState(() {});
    });

    _ttsAudioReadySub = _ttsPlayback.audioReadyStream.listen((data) {
      if (!mounted) return;
      final uttId = data['utterance_id'];
      final path = data['audio_path'];
      if (uttId == null || path == null) return;
      ChatMessageRecord? recordToUpdate;
      setState(() {
        for (var i = _messages.length - 1; i >= 0; i--) {
          if (_messages[i].utteranceId == uttId ||
              (_messages[i].utteranceId == null &&
                  !_messages[i].isUser &&
                  i == _messages.length - 1)) {
            final old = _messages[i];
            final updated = _Msg(
              old.isUser,
              old.text,
              old.time,
              id: old.id,
              isStreaming: old.isStreaming,
              isVoice: old.isVoice,
              voiceDuration: old.voiceDuration,
              localAudioPath: old.localAudioPath,
              waveform: old.waveform,
              turnId: old.turnId,
              transcription: old.transcription,
              utteranceId: old.utteranceId ?? uttId,
              audioPath: path,
            );
            _messages[i] = updated;
            recordToUpdate = updated.toRecord();
            break;
          }
        }
      });
      if (recordToUpdate != null && recordToUpdate!.id.isNotEmpty) {
        _chatController.updateMessage(recordToUpdate!.id, recordToUpdate!);
      }
    });

    if (widget.initialMessages != null) {
      _messages = widget.initialMessages!.map(_Msg.fromRecord).toList();
    }

    if (widget.chatController != null) {
      _chatController = widget.chatController!;
      _ownsChatController = false;
      if (_chatController.isLoaded) {
        _initChatHistory();
      } else {
        _chatController.load().then((_) {
          if (mounted) _initChatHistory();
        });
      }
    } else {
      _chatController = ChatController();
      _ownsChatController = true;
      _chatController.load().then((_) {
        if (mounted) _initChatHistory();
      });
    }

    _amplitudeSub = _audioRecorder.amplitudeStream.listen((amp) {
      if (!mounted || !_isRecording) return;
      setState(() => _currentAmplitude = amp);
    });

    _wsAudioReceivedSub = _wsService.audioReceivedStream.listen((data) {
      if (!mounted) return;
      final wav = data['wav_file'] as String?;
      final dur = data['duration_ms'] as int? ?? 0;
      debugPrint('[ChatPage] Audio captured & saved on server: $wav ($dur ms)');
    });

    _wsTranscriptFinalSub = _wsService.transcriptFinalStream.listen((data) {
      if (!mounted || _callActive) return;
      final text = data['text'] as String? ?? '';
      final turnId = data['turn_id'] as String? ?? '';
      if (text.isNotEmpty) {
        ChatMessageRecord? recordToUpdate;
        setState(() {
          if (_transcribingTurnId == turnId || turnId.isEmpty) {
            _transcribingTurnId = null;
          }
          _awaitingSolReply = true;
          for (var i = _messages.length - 1; i >= 0; i--) {
            if (_messages[i].isVoice &&
                (_messages[i].turnId == turnId || turnId.isEmpty)) {
              final old = _messages[i];
              final updated = _Msg(
                old.isUser,
                text,
                old.time,
                id: old.id,
                isVoice: true,
                voiceDuration: old.voiceDuration,
                localAudioPath: old.localAudioPath,
                waveform: old.waveform,
                turnId: old.turnId,
                transcription: text,
              );
              _messages[i] = updated;
              recordToUpdate = updated.toRecord();
              break;
            }
          }
        });
        if (recordToUpdate != null && recordToUpdate!.id.isNotEmpty) {
          _chatController.updateMessage(recordToUpdate!.id, recordToUpdate!);
        }
        _scrollDown();
      }
    });

    _wsTranscriptFailedSub = _wsService.transcriptFailedStream.listen((data) {
      if (!mounted || _callActive) return;
      final reason = data['reason'] as String? ?? '';
      final turnId = data['turn_id'] as String? ?? '';
      final label = reason == 'silence'
          ? '(No speech detected)'
          : '(Unintelligible audio)';
      ChatMessageRecord? recordToUpdate;
      setState(() {
        if (_transcribingTurnId == turnId || turnId.isEmpty) {
          _transcribingTurnId = null;
        }
        _awaitingSolReply = false;
        for (var i = _messages.length - 1; i >= 0; i--) {
          if (_messages[i].isVoice &&
              (_messages[i].turnId == turnId || turnId.isEmpty)) {
            final old = _messages[i];
            final updated = _Msg(
              old.isUser,
              old.text,
              old.time,
              id: old.id,
              isVoice: true,
              voiceDuration: old.voiceDuration,
              localAudioPath: old.localAudioPath,
              waveform: old.waveform,
              turnId: old.turnId,
              transcription: label,
            );
            _messages[i] = updated;
            recordToUpdate = updated.toRecord();
            break;
          }
        }
      });
      if (recordToUpdate != null && recordToUpdate!.id.isNotEmpty) {
        _chatController.updateMessage(recordToUpdate!.id, recordToUpdate!);
      }
    });

    _wsStatusSub = _wsService.statusStream.listen((status) {
      if (!mounted) return;
      setState(() {
        _wsStatus = status;
        if (status == CompanionConnectionStatus.connected) {
          _offlineBannerDismissed = false;
        } else {
          _awaitingSolReply = false;
          _transcribingTurnId = null;
          // Clean up any empty unfinished streaming bubble so it never sticks.
          if (_messages.isNotEmpty &&
              !_messages.last.isUser &&
              _messages.last.isStreaming &&
              _messages.last.text.trim().isEmpty) {
            _messages.removeLast();
          }
          // If the connection dropped before Sol replied to a journal opener,
          // allow retrying cleanly once reconnected.
          if (_messages.isEmpty && !_journalOpenerBlockedBySafety) {
            _journalOpenerSent = false;
          }
        }
      });
      _modalSetState?.call(() {});
      if (status == CompanionConnectionStatus.connected) {
        _wsService.sendSessionConfigure(
          mode: 'chat_voice_playback',
          ttsEnabled: _ttsEnabled,
          localOnlyTts: _localOnlyTts,
          voiceId: _selectedVoiceId,
          speed: _ttsSpeed,
          // A resumed conversation brings its summary and last few turns, so
          // Sol remembers what was said even on a fresh connection.
          resume: resumeBlock(_chatController.activeConversation),
          seedContext: widget.seedContext,
        );
        unawaited(_maybeDispatchJournalOpener());
      }
    });

    _wsLatencySub = _wsService.latencyStream.listen((latency) {
      if (!mounted) return;
      setState(() => _lastLatencyMs = latency);
      _modalSetState?.call(() {});
    });

    _wsStartSub = _wsService.llmStartStream.listen((data) {
      if (!mounted || _callActive) return;
      final msgId = 'msg_${DateTime.now().microsecondsSinceEpoch}';
      final uttId = data['utterance_id'] as String?;
      final turnId = data['turn_id'] as String?;
      setState(() {
        _transcribingTurnId = null;
        _awaitingSolReply = false;
        if (_messages.isEmpty || !_messages.last.isStreaming) {
          _messages.add(
            _Msg(
              false,
              '',
              _now(),
              id: msgId,
              isStreaming: true,
              utteranceId: uttId,
              turnId: turnId,
            ),
          );
        }
      });
      _scrollDown();
    });

    _wsChunkSub = _wsService.llmChunkStream.listen((data) {
      if (!mounted || _callActive) return;
      final delta = data['delta'] as String? ?? '';
      final uttId = data['utterance_id'] as String?;
      final turnId = data['turn_id'] as String?;
      setState(() {
        if (delta.isNotEmpty) _awaitingSolReply = false;
        if (_messages.isNotEmpty &&
            !_messages.last.isUser &&
            _messages.last.isStreaming) {
          final old = _messages.last;
          _messages[_messages.length - 1] = _Msg(
            false,
            old.text + delta,
            old.time,
            id: old.id,
            isStreaming: true,
            utteranceId: uttId ?? old.utteranceId,
            turnId: turnId ?? old.turnId,
            audioPath: old.audioPath,
          );
        } else {
          final msgId = 'msg_${DateTime.now().microsecondsSinceEpoch}';
          _messages.add(
            _Msg(
              false,
              delta,
              _now(),
              id: msgId,
              isStreaming: true,
              utteranceId: uttId,
              turnId: turnId,
            ),
          );
        }
      });
      _scrollDown();
    });

    _wsDoneSub = _wsService.llmDoneStream.listen((data) {
      if (!mounted || _callActive) return;
      if (data['error'] == true) {
        // The reply broke off (the language model failed). Nothing half-written is kept as Sol's answer; the server
        // keeps the person's words, so the next message carries on from them.
        setState(() {
          _awaitingSolReply = false;
          _transcribingTurnId = null;
          if (_messages.isNotEmpty && !_messages.last.isUser && _messages.last.isStreaming) {
            _messages.removeLast();
          }
          if (_showJournalSeed && _messages.isEmpty && !_journalOpenerBlockedBySafety) {
            _journalOpenerSent = false;
            _journalOpenerFailed = true;
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Sol couldn't finish that reply. Send another message to carry on.")),
        );
        _chatController.notifyConversationIdle();
        return;
      }
      final finalText = data['text'] as String? ?? '';
      final uttId = data['utterance_id'] as String?;
      final turnId = data['turn_id'] as String?;
      ChatMessageRecord? completedRecord;

      final rawSuggestions = data['suggestions'];
      List<String>? newSuggestions;
      if (rawSuggestions is List && rawSuggestions.isNotEmpty) {
        final parsed = rawSuggestions
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList();
        if (parsed.isNotEmpty) {
          newSuggestions = parsed;
        }
      }
      newSuggestions ??= _generateLocalSuggestions(
        finalText.isNotEmpty
            ? finalText
            : (_messages.isNotEmpty ? _messages.last.text : ''),
      );

      setState(() {
        _awaitingSolReply = false;
        _transcribingTurnId = null;
        if (_messages.isNotEmpty &&
            !_messages.last.isUser &&
            _messages.last.isStreaming) {
          final old = _messages.last;
          final completed = _Msg(
            false,
            finalText.isNotEmpty ? finalText : old.text,
            _now(),
            id: old.id,
            isStreaming: false,
            utteranceId: uttId ?? old.utteranceId,
            turnId: turnId ?? old.turnId,
            audioPath: old.audioPath,
          );
          _messages[_messages.length - 1] = completed;
          completedRecord = completed.toRecord();
        } else {
          final completed = _Msg(
            false,
            finalText,
            _now(),
            id: 'msg_${DateTime.now().microsecondsSinceEpoch}',
            isStreaming: false,
            utteranceId: uttId,
            turnId: turnId,
          );
          _messages.add(completed);
          completedRecord = completed.toRecord();
        }
        _chips = newSuggestions!;
      });
      if (completedRecord != null) {
        _chatController
            .addMessage(completedRecord!)
            .then((_) => _maybeSummarize());
      }
      _scrollDown();
      _chatController.notifyConversationIdle();
    });

    // The server reads each turn as it happens (with its running memory of the conversation) when the
    // person has agreed; that reading belongs to the message they just sent.
    _wsEmotionSub = _wsService.emotionUpdateStream.listen((data) {
      if (CompanionWebSocketService.emotionProvider?.call() == false) return;
      final reading = JournalAnalysis(transcript: '', emotion: data)
          .toResults(sessionId: data['turn_id'] as String? ?? '')
          .firstOrNull
          ?.copyWith(origin: EmotionOrigin.chat, inContext: true);
      if (reading != null) _chatController.attachToLatestUserMessage(reading);
    });
    _chatController.titleGenerator ??= _wsService.generateConversationTitle;

    final draft = widget.initialDraft?.trim();
    if (draft != null && draft.isNotEmpty) {
      _input.text = draft;
      _input.selection = TextSelection.collapsed(offset: draft.length);
    }

    _input.addListener(() => setState(() {}));

    // Load saved host/port first, then auto-connect with the real endpoint so we
    // never race against the default host and get stuck on "Connection lost".
    if (widget.webSocketService != null) {
      if (widget.autoConnect &&
          !CompanionServerConfig.isTestEnvironment &&
          _wsStatus != CompanionConnectionStatus.connected &&
          _wsStatus != CompanionConnectionStatus.connecting) {
        _wsService.connect(sessionId: _chatController.activeConversation?.id);
      }
    }
    _loadSavedServerConfig();

    if (_wsStatus == CompanionConnectionStatus.connected &&
        _journalOpenerPending) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_maybeDispatchJournalOpener());
        }
      });
    }
  }

  Future<void> _maybeDispatchJournalOpener() async {
    final seed = widget.journalSeed;
    if (seed == null ||
        _journalSeedDismissed ||
        _journalOpenerSent ||
        _journalOpenerDispatching ||
        _journalOpenerBlockedBySafety ||
        _messages.isNotEmpty) {
      return;
    }
    if (_wsStatus != CompanionConnectionStatus.connected) return;

    _journalOpenerDispatching = true;
    try {
      // Safety first — never bypass the screener for journal-seeded chat.
      final assessment = await widget.safetyController.assessText(
        source: 'journal_chat',
        text: seed.journalText,
      );
      if (!mounted) return;
      if (assessment.level != SafetyLevel.clear) {
        setState(() {
          _journalOpenerBlockedBySafety = true;
          _awaitingSolReply = false;
        });
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => SupportResourcesPage(
              safetyController: widget.safetyController,
              profileController: widget.profileController,
              assessment: assessment,
            ),
          ),
        );
        return;
      }

      if (_wsStatus != CompanionConnectionStatus.connected ||
          _journalOpenerSent ||
          _journalSeedDismissed ||
          _messages.isNotEmpty) {
        return;
      }

      setState(() {
        _journalOpenerSent = true;
        _journalOpenerFailed = false;
        _awaitingSolReply = true;
      });
      await _wsService.sendJournalOpen(
        text: seed.journalText,
        confirmedMood: seed.confirmedMood,
      );
    } finally {
      _journalOpenerDispatching = false;
    }
  }

  void _retryJournalOpener() {
    setState(() => _journalOpenerFailed = false);
    if (_wsStatus == CompanionConnectionStatus.connected) {
      unawaited(_maybeDispatchJournalOpener());
    } else {
      _wsService.connect(sessionId: _chatController.activeConversation?.id);
    }
  }

  String _formatSeconds(int totalSeconds) {
    final s = totalSeconds < 0 ? 0 : totalSeconds;
    final m = s ~/ 60;
    final rem = s % 60;
    return '$m:${rem.toString().padLeft(2, '0')}';
  }

  List<String> _generateLocalSuggestions(String text) {
    final lower = text.toLowerCase();
    if (lower.contains('breathe') ||
        lower.contains('breath') ||
        lower.contains('chest')) {
      return const [
        "Let's try 1 minute",
        'I feel tension in my shoulders',
        'Can we try something else?',
      ];
    }
    if (lower.contains('sleep') ||
        lower.contains('night') ||
        lower.contains('rest') ||
        lower.contains('unwind')) {
      return const [
        'My mind is racing a bit',
        'Help me wind down',
        "I'll try to rest now",
      ];
    }
    if (lower.contains('anxious') ||
        lower.contains('worry') ||
        lower.contains('stress') ||
        lower.contains('overwhelm')) {
      return const [
        'It feels overwhelming',
        'Can you stay with me?',
        'Help me ground myself',
      ];
    }
    if (text.contains('?')) {
      return const [
        "I'm not really sure",
        'Tell me more about that',
        'A little bit of both',
      ];
    }
    return const [
      'Tell me more',
      'That resonates with me',
      'What should I do next?',
    ];
  }

  void _initChatHistory() {
    if (widget.initialMessages != null) return;
    final activeConv = _chatController.activeConversation;
    if (activeConv != null && activeConv.messages.isNotEmpty) {
      _messages = activeConv.messages.map(_Msg.fromRecord).toList();
      if (_messages.isNotEmpty && !_messages.last.isUser) {
        _chips = _generateLocalSuggestions(_messages.last.text);
      }
      if (mounted) {
        setState(() {});
      }
      _scrollDown();
    }
  }

  bool _summarizing = false;

  /// Folds older turns into the conversation's summary once enough have piled
  /// up. Quiet: nothing in the chat changes, and a missing answer just means
  /// trying again after a later turn.
  Future<void> _maybeSummarize() async {
    if (_summarizing || _wsStatus != CompanionConnectionStatus.connected) {
      return;
    }
    final conversation = _chatController.activeConversation;
    if (conversation == null) return;
    final plan = planSummary(conversation);
    if (plan == null) return;
    _summarizing = true;
    try {
      final summary = await _wsService.requestSummary(
        messages: turnsOf(plan.toSummarize),
        previousSummary: conversation.summary,
      );
      if (summary != null) {
        await _chatController.setSummary(
          conversation.id,
          summary,
          plan.throughId,
        );
      }
    } finally {
      _summarizing = false;
    }
  }

  void _startNewConversation() {
    final newConv = _chatController.startNewConversation();
    setState(() {
      _journalSeedDismissed = true;
      _messages = newConv.messages.map(_Msg.fromRecord).toList();
      _chips = _welcomeStarters();
    });
    if (widget.autoConnect && !CompanionServerConfig.isTestEnvironment) {
      _wsService.connect(sessionId: newConv.id);
    }
  }

  void _switchConversation(String id) {
    _chatController.switchConversation(id);
    final conv = _chatController.activeConversation;
    if (conv != null) {
      setState(() {
        _journalSeedDismissed = true;
        _messages = conv.messages.map(_Msg.fromRecord).toList();
        if (_messages.isNotEmpty && !_messages.last.isUser) {
          _chips = _generateLocalSuggestions(_messages.last.text);
        } else {
          _chips = _welcomeStarters();
        }
      });
      if (widget.autoConnect && !CompanionServerConfig.isTestEnvironment) {
        _wsService.connect(sessionId: conv.id);
      }
      _scrollDown();
    }
  }

  void _deleteConversation(String id) {
    _chatController.deleteConversation(id);
    final conv = _chatController.activeConversation;
    if (conv != null) {
      setState(() {
        _messages = conv.messages.map(_Msg.fromRecord).toList();
      });
    }
  }

  void _loadSavedServerConfig() {
    SharedPreferences.getInstance()
        .then((prefs) {
          final configuredHost = prefs.getString(
            CompanionServerConfig.prefKeyHost,
          );
          final savedHost =
              configuredHost == null || configuredHost.trim().isEmpty
              ? (CompanionServerConfig.isTestEnvironment
                    ? CompanionServerConfig.defaultLocalhost
                    : CompanionServerConfig.defaultTailscaleHttps)
              : configuredHost;
          final savedPort =
              prefs.getInt(CompanionServerConfig.prefKeyPort) ??
              (savedHost.trim().toLowerCase().startsWith('https://')
                  ? CompanionServerConfig.defaultHttpsPort
                  : CompanionServerConfig.defaultPort);
          _ttsEnabled = prefs.getBool('companion_tts_enabled') ?? true;
          _localOnlyTts = prefs.getBool('companion_tts_local_only') ?? true;
          _selectedVoiceId =
              prefs.getString('companion_tts_voice_id') ?? 'af_bella';
          _ttsSpeed = prefs.getDouble('companion_tts_speed') ?? 0.96;

          _wsService.host = savedHost;
          if (savedPort > 0) {
            _wsService.port = savedPort;
          }
          if (mounted) setState(() {});

          // Auto-connect once saved config is loaded if not already connected/connecting.
          if (mounted &&
              widget.autoConnect &&
              !CompanionServerConfig.isTestEnvironment &&
              _wsService.status != CompanionConnectionStatus.connected &&
              _wsService.status != CompanionConnectionStatus.connecting) {
            _wsService.connect(
              sessionId: _chatController.activeConversation?.id,
            );
          }
        })
        .catchError((_) {
          if (mounted &&
              widget.autoConnect &&
              !CompanionServerConfig.isTestEnvironment &&
              _wsService.status != CompanionConnectionStatus.connected &&
              _wsService.status != CompanionConnectionStatus.connecting) {
            _wsService.connect(
              sessionId: _chatController.activeConversation?.id,
            );
          }
        });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        mounted &&
        widget.autoConnect &&
        !CompanionServerConfig.isTestEnvironment &&
        !_wsService.isManualDisconnect &&
        _wsService.status != CompanionConnectionStatus.connected &&
        _wsService.status != CompanionConnectionStatus.connecting) {
      _wsService.connect(sessionId: _chatController.activeConversation?.id);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _chatController.notifyConversationIdle();
    if (_ownsChatController) {
      _chatController.dispose();
    }
    _ttsPlayingSub?.cancel();
    _ttsAudioReadySub?.cancel();
    if (widget.ttsPlaybackService == null) {
      _ttsPlayback.dispose();
    }
    _recordingTimer?.cancel();
    _audioFrameSub?.cancel();
    _amplitudeSub?.cancel();
    _wsAudioReceivedSub?.cancel();
    _wsTranscriptFinalSub?.cancel();
    _wsTranscriptFailedSub?.cancel();
    if (widget.audioRecorderService == null) {
      _audioRecorder.dispose();
    }
    _wsStatusSub?.cancel();
    _wsLatencySub?.cancel();
    _wsStartSub?.cancel();
    _wsChunkSub?.cancel();
    _wsDoneSub?.cancel();
    _wsEmotionSub?.cancel();
    _closeReading();
    if (widget.webSocketService == null) {
      _wsService.dispose();
    }
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _showOfflineSpeechPrompt() async {
    if (!mounted) return;
    final openPerms = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ConsentSheet(
        key: const ValueKey('offline-speech-required-sheet'),
        title: 'Keep your voice on this phone',
        body:
            'Notice how I sound is off, so raw audio is not sent to your server. '
            'Download the offline speech model to use voice messages privately on this phone, '
            'or turn on "Notice how I sound" in Permissions & privacy.',
        allowLabel: 'Download offline speech model',
        declineLabel: 'Not now',
        allowKey: const ValueKey('offline-speech-open-perms'),
        declineKey: const ValueKey('offline-speech-cancel'),
        onAllow: () => Navigator.of(ctx).pop(true),
        onDecline: () => Navigator.of(ctx).pop(false),
      ),
    );
    if (openPerms == true && mounted) {
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const PermissionsPage()));
    }
  }

  Future<bool> _confirmCallWhenVoiceReadingOff() async {
    if (CompanionWebSocketService.emotionProvider?.call() != false) return true;
    if (!mounted) return false;
    final proceed = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ConsentSheet(
        key: const ValueKey('call-audio-notice-sheet'),
        title: 'Live call streams audio to your server',
        body:
            'Notice how I sound is off, so emotion analysis is strictly turned off. '
            'Live calls still send audio to your server for speech-to-text only '
            '(offline speech works in Chat voice messages and Journals). '
            'Do you still want to continue?',
        allowLabel: 'Continue without emotion reading',
        declineLabel: 'Cancel',
        allowKey: const ValueKey('call-audio-continue'),
        declineKey: const ValueKey('call-audio-cancel'),
        onAllow: () => Navigator.of(ctx).pop(true),
        onDecline: () => Navigator.of(ctx).pop(false),
      ),
    );
    return proceed == true;
  }

  Future<void> _startRecording() async {
    final allowServerAudio =
        CompanionWebSocketService.emotionProvider?.call() ?? false;
    PhoneTranscriber? localTranscriber;
    if (!allowServerAudio) {
      localTranscriber =
          await (widget.transcriberFor ?? PhoneSpeech.transcriber)();
      if (!mounted) return;
      if (localTranscriber == null) {
        await _showOfflineSpeechPrompt();
        return;
      }
    }

    _localOnlyVoiceRecording = !allowServerAudio;
    _activeLocalTranscriber = localTranscriber;
    _recordingTimer?.cancel();
    final turnId =
        'turn_${DateTime.now().millisecondsSinceEpoch.toRadixString(16)}';
    _activeAudioTurnId = turnId;
    _recordedAudioChunks.clear();

    setState(() {
      _journalOpenerSent = true;
      _isRecording = true;
      _isLocked = false;
      _recordingSeconds = 0;
      _dragOffset = 0.0;
      _cancelTriggered = false;
      _currentAmplitude = 0.0;
    });

    _recordingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_isRecording) return;
      setState(() => _recordingSeconds++);
    });

    final started = await _audioRecorder.startRecording(
      sampleRate: 16000,
      frameMs: 100,
    );

    if (!started) {
      debugPrint('[ChatPage] Failed to start audio recorder');
      _cancelRecording();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Microphone permission needed to record.'),
            duration: Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    if (!_localOnlyVoiceRecording &&
        _wsStatus == CompanionConnectionStatus.connected) {
      _wsService.sendAudioStart(
        turnId: turnId,
        sampleRate: 16000,
        frameMs: 100,
      );
    }

    await _audioFrameSub?.cancel();
    _audioFrameSub = _audioRecorder.audioStream.listen((chunk) {
      if (!_isRecording) return;
      _recordedAudioChunks.add(chunk);
      if (!_localOnlyVoiceRecording &&
          _wsStatus == CompanionConnectionStatus.connected) {
        _wsService.sendAudioChunk(chunk);
      }
    });
  }

  Future<void> _cancelRecording() async {
    final turnId = _activeAudioTurnId;
    final wasLocalOnly = _localOnlyVoiceRecording;
    _activeAudioTurnId = null;
    _localOnlyVoiceRecording = false;
    _activeLocalTranscriber = null;
    _recordedAudioChunks.clear();
    _recordingTimer?.cancel();
    final sub = _audioFrameSub;
    _audioFrameSub = null;
    if (sub != null) unawaited(sub.cancel());
    await _audioRecorder.cancelRecording();

    if (!wasLocalOnly &&
        turnId != null &&
        _wsStatus == CompanionConnectionStatus.connected) {
      _wsService.sendAudioCancel(turnId: turnId);
    }

    if (!mounted) return;
    setState(() {
      _isRecording = false;
      _isLocked = false;
      _dragOffset = 0.0;
      _cancelTriggered = false;
      _currentAmplitude = 0.0;
    });
  }

  Future<void> _sendRecording() async {
    final turnId = _activeAudioTurnId;
    final localOnly = _localOnlyVoiceRecording;
    final localTranscriber = _activeLocalTranscriber;
    _activeAudioTurnId = null;
    _localOnlyVoiceRecording = false;
    _activeLocalTranscriber = null;
    _recordingTimer?.cancel();
    final sub = _audioFrameSub;
    _audioFrameSub = null;
    if (sub != null) unawaited(sub.cancel());
    await _audioRecorder.stopRecording();

    // Accumulate all recorded PCM chunks
    final pcmBytes = BytesBuilder();
    for (final c in _recordedAudioChunks) {
      pcmBytes.add(c);
    }
    final allPcm = pcmBytes.toBytes();
    _recordedAudioChunks.clear();

    if (localOnly) {
      if (mounted) {
        setState(() {
          _isRecording = false;
          _isLocked = false;
          _dragOffset = 0.0;
          _cancelTriggered = false;
          _currentAmplitude = 0.0;
          _isTranscribingLocalVoice = true;
        });
        _scrollDown();
      }
      var spoken = '';
      try {
        spoken = (await localTranscriber?.transcribe(allPcm))?.trim() ?? '';
      } finally {
        if (mounted) setState(() => _isTranscribingLocalVoice = false);
      }
      if (!mounted) return;
      if (spoken.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Couldn't make out any words. Try again."),
            duration: Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }
      // Only the transcribed text is sent to the companion LLM; raw audio stays on this phone.
      await _send(spoken);
      return;
    }

    String? localAudioPath;
    List<double>? waveform;

    if (allPcm.isNotEmpty) {
      waveform = PcmAudioRecorderService.extractWaveform(allPcm, barCount: 24);
      try {
        final wavData = PcmAudioRecorderService.createWav(
          allPcm,
          sampleRate: 16000,
          channels: 1,
          bitsPerSample: 16,
        );
        final tempDir = await getTemporaryDirectory();
        final filePath =
            '${tempDir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.wav';
        final file = File(filePath);
        await file.writeAsBytes(wavData, flush: true);
        localAudioPath = filePath;
      } catch (e) {
        debugPrint('[ChatPage] Error saving local WAV audio: $e');
      }
    }

    waveform ??= _mockSpeechWaveform;

    final sec = _recordingSeconds < 1 ? 1 : _recordingSeconds;
    final durMs = sec * 1000;
    final durStr = _formatSeconds(sec);

    final voiceRecord = ChatMessageRecord(
      id: 'msg_${DateTime.now().microsecondsSinceEpoch}',
      isUser: true,
      text: 'Audio reflection',
      timestamp: DateTime.now(),
      isVoice: true,
      voiceDuration: durStr,
      localAudioPath: localAudioPath,
      waveform: waveform,
      turnId: turnId,
    );

    if (turnId != null && _wsStatus == CompanionConnectionStatus.connected) {
      _wsService.sendAudioEnd(turnId: turnId, durationMs: durMs);
    }

    if (!mounted) return;
    setState(() {
      _messages.add(_Msg.fromRecord(voiceRecord));
      if (turnId != null && _wsStatus == CompanionConnectionStatus.connected) {
        _transcribingTurnId = turnId;
      }
      _isRecording = false;
      _isLocked = false;
      _dragOffset = 0.0;
      _cancelTriggered = false;
      _currentAmplitude = 0.0;
    });
    _chatController.addMessage(voiceRecord);
    _scrollDown();

    if (_wsStatus != CompanionConnectionStatus.connected) {
      Future.delayed(const Duration(milliseconds: 1400), () {
        if (!mounted) return;
        final replyRecord = ChatMessageRecord(
          id: 'msg_${DateTime.now().microsecondsSinceEpoch}',
          isUser: false,
          text: _replies[_replyIndex % _replies.length],
          timestamp: DateTime.now(),
        );
        _replyIndex++;
        setState(() => _messages.add(_Msg.fromRecord(replyRecord)));
        _chatController.addMessage(replyRecord);
        _scrollDown();
      });
    }
  }

  String _now() {
    final d = DateTime.now();
    var h = d.hour % 12;
    if (h == 0) h = 12;
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m ${d.hour >= 12 ? 'PM' : 'AM'}';
  }

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _send(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) return;
    _input.clear();
    final userRecord = ChatMessageRecord(
      id: 'msg_${DateTime.now().microsecondsSinceEpoch}',
      isUser: true,
      text: text,
      timestamp: DateTime.now(),
    );
    setState(() {
      _journalOpenerSent = true;
      _journalOpenerFailed = false;
      _messages.add(_Msg.fromRecord(userRecord));
      _chips = [];
    });
    _chatController.addMessage(userRecord);
    _scrollDown();

    // Safety first — never bypass the screener.
    final assessment = await widget.safetyController.assessText(
      source: 'chat',
      text: text,
    );
    if (assessment.level != SafetyLevel.clear) {
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SupportResourcesPage(
            safetyController: widget.safetyController,
            profileController: widget.profileController,
            assessment: assessment,
          ),
        ),
      );
      return;
    }

    if (!mounted) return;

    if (_wsStatus == CompanionConnectionStatus.connected) {
      setState(() => _awaitingSolReply = true);
      _scrollDown();
      await _wsService.sendTextMessage(text, simulateStream: true);
      return;
    }

    final replyRecord = ChatMessageRecord(
      id: 'msg_${DateTime.now().microsecondsSinceEpoch}',
      isUser: false,
      text: _replies[_replyIndex % _replies.length],
      timestamp: DateTime.now(),
    );
    _replyIndex++;
    setState(() {
      _messages.add(_Msg.fromRecord(replyRecord));
      _chips = _generateLocalSuggestions(replyRecord.text);
    });
    _chatController.addMessage(replyRecord);
    _scrollDown();
  }

  OverlayEntry? _readingPopover;

  void _closeReading() {
    final entry = _readingPopover;
    _readingPopover = null;
    if (entry != null && entry.mounted) entry.remove();
  }

  /// Long-press on one of the person's messages: a small card saying how that message read, in the
  /// context of the conversation. A message with no reading yet is read now (needs the server and the OK).
  void _showReading(String messageId, Rect anchor) {
    final conv = _chatController.activeConversation;
    if (conv == null) return;
    final index = conv.messages.indexWhere((m) => m.id == messageId);
    if (index < 0) return;
    final message = conv.messages[index];
    _closeReading();
    HapticFeedback.mediumImpact();
    _readingPopover = showMessageReading(
      context: context,
      anchor: anchor,
      message: message,
      read: _chatController.canReadMessages
          ? () => _chatController.readMessage(conv.id, messageId)
          : null,
      onKeep: KeepMoment.available
          ? (reading) => KeepMoment.open(
              context,
              MomentEntry(
                text: message.spokenText,
                source: MomentSource.chat,
                sourceRef: 'chat:${message.id}',
                at: message.timestamp,
                reading: reading ?? message.reading,
              ),
            )
          : null,
    );
  }

  void _openBreakdown() {
    final conv = _chatController.activeConversation;
    if (conv == null) return;
    _closeReading();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ConversationBreakdownPage(
          chatController: _chatController,
          conversationId: conv.id,
          safetyController: widget.safetyController,
          profileController: widget.profileController,
          keptMoments: ChatPage.keptMoments,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: colors.background,
      endDrawer: ChatSidePanel(
        chatController: _chatController,
        activeThreadId: _chatController.activeConversation?.id,
        isServerConnected: _wsStatus == CompanionConnectionStatus.connected,
        isServerConnecting: _wsStatus == CompanionConnectionStatus.connecting,
        lastLatencyMs: _lastLatencyMs,
        onSelectThread: (thread) => _switchConversation(thread.id),
        onNewConversation: _startNewConversation,
        onDeleteThread: _deleteConversation,
        onOpenBreakdown: _openBreakdown,
        onOpenServerSettings: _showConnectionSettingsDialog,
      ),
      body: ClipRect(
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.8, -1),
                    radius: 1.4,
                    colors: [
                      colors.ambientGlowTop,
                      colors.ambientGlowTop.withValues(alpha: 0),
                    ],
                    stops: const [0, 0.6],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(-0.9, 1.1),
                    radius: 1.3,
                    colors: [
                      colors.ambientGlowBottom,
                      colors.ambientGlowBottom.withValues(alpha: 0),
                    ],
                    stops: const [0, 0.6],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: Column(
                      children: [
                        _buildHeader(),
                        AnimatedBuilder(
                          animation: _chatController,
                          builder: (context, _) {
                            final q = _chatController.highlightQuery;
                            if (q == null || q.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            return Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              decoration: const BoxDecoration(
                                color: Color(0xFFFFF3D1),
                                border: Border(
                                  bottom: BorderSide(color: Color(0x33B48228)),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.search_rounded,
                                    size: 16,
                                    color: Color(0xFF8A5A10),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Highlighting "$q"',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFF5A3D10),
                                      ),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () =>
                                        _chatController.setHighlightQuery(null),
                                    style: TextButton.styleFrom(
                                      minimumSize: Size.zero,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    child: const Text(
                                      'Clear',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w800,
                                        color: Color(0xFF8A5A10),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                        if (_showJournalSeed)
                          _buildJournalSeedBanner(widget.journalSeed!),
                        if (!_offlineBannerDismissed &&
                            !(_journalOpenerPending &&
                                (_wsStatus ==
                                        CompanionConnectionStatus.disconnected ||
                                    _wsStatus ==
                                        CompanionConnectionStatus.error)) &&
                            (_wsStatus ==
                                    CompanionConnectionStatus.disconnected ||
                                _wsStatus == CompanionConnectionStatus.error))
                          _buildOfflineBanner(),
                        Expanded(
                          child: _journalOpenerPending &&
                                  (_journalOpenerFailed ||
                                      _wsStatus ==
                                          CompanionConnectionStatus
                                              .disconnected ||
                                      _wsStatus ==
                                          CompanionConnectionStatus.error)
                              ? _buildJournalOpenerErrorCard()
                              : _messages.isEmpty &&
                                      !_isTranscribingLocalVoice &&
                                      !_awaitingSolReply &&
                                      !_journalOpenerPending
                              ? _ChatWelcome(
                                  starters: _welcomeStarters(),
                                  onSelect: _send,
                                )
                              : AnimatedBuilder(
                                  animation: _chatController,
                                  builder: (context, _) {
                                    final query =
                                        _chatController.highlightQuery ?? '';
                                    final showLocalTranscribing =
                                        _isTranscribingLocalVoice;
                                    final hasStreamingSol =
                                        _messages.isNotEmpty &&
                                        !_messages.last.isUser &&
                                        _messages.last.isStreaming;
                                    final showSolTyping =
                                        (_awaitingSolReply ||
                                            (_journalOpenerPending &&
                                                _wsStatus ==
                                                    CompanionConnectionStatus
                                                        .connecting)) &&
                                        !hasStreamingSol;
                                    final extraItems =
                                        (showLocalTranscribing ? 1 : 0) +
                                        (showSolTyping ? 1 : 0);
                                    return ListView.builder(
                                      controller: _scroll,
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        8,
                                        16,
                                        12,
                                      ),
                                      itemCount:
                                          _messages.length + extraItems,
                                      itemBuilder: (_, i) {
                                        if (i >= _messages.length) {
                                          final extraIndex =
                                              i - _messages.length;
                                          if (showLocalTranscribing &&
                                              extraIndex == 0) {
                                            return const _LocalTranscribingBubble();
                                          }
                                          return const _SolTypingBubble();
                                        }
                                        final msg = _messages[i];
                                        final isTranscribingVoice =
                                            msg.isVoice &&
                                            (msg.transcription == null ||
                                                msg.transcription!.isEmpty) &&
                                            _transcribingTurnId != null &&
                                            msg.turnId == _transcribingTurnId;
                                        final isSpeaking =
                                            !msg.isUser &&
                                            (_ttsPlayback.isPlaying ||
                                                _ttsPlayback
                                                    .isReceivingStream) &&
                                            ((_ttsPlayback.activeUtteranceId !=
                                                        null &&
                                                    _ttsPlayback
                                                            .activeUtteranceId ==
                                                        msg.utteranceId) ||
                                                (_ttsPlayback
                                                            .activePlayingPath !=
                                                        null &&
                                                    _ttsPlayback
                                                            .activePlayingPath ==
                                                        msg.audioPath) ||
                                                (_ttsPlayback
                                                            .activeUtteranceId ==
                                                        null &&
                                                    i == _messages.length - 1));

                                        return _Bubble(
                                          msg: msg,
                                          highlightQuery: query,
                                          isSpeaking: isSpeaking,
                                          isTranscribing: isTranscribingVoice,
                                          onRetryVoice:
                                              msg.isVoice &&
                                                  (msg.transcription ==
                                                          '(Unintelligible audio)' ||
                                                      msg.transcription ==
                                                          '(No speech detected)')
                                              ? _startRecording
                                              : null,
                                          onLongPress:
                                              msg.isUser &&
                                                  msg.id != null &&
                                                  !msg.isStreaming
                                              ? (anchor) => _showReading(
                                                  msg.id!,
                                                  anchor,
                                                )
                                              : null,
                                          onCancelVoice: () =>
                                              _ttsPlayback.cancelVoice(
                                                utteranceId: msg.utteranceId,
                                              ),
                                          onReplayVoice: msg.audioPath != null
                                              ? () =>
                                                    _ttsPlayback.playAudioFile(
                                                      msg.audioPath!,
                                                      utteranceId:
                                                          msg.utteranceId,
                                                    )
                                              : null,
                                        );
                                      },
                                    );
                                  },
                                ),
                        ),
                        if (_messages.isNotEmpty) _buildChips(),
                        _buildInputBar(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatJournalSeedDate(DateTime date) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final entryDay = DateTime(date.year, date.month, date.day);
    final diff = today.difference(entryDay).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[date.month - 1]} ${date.day}';
  }

  Widget _buildJournalSeedBanner(JournalChatSeed seed) {
    final dateLabel = _formatJournalSeedDate(seed.entryDate);
    final mood = seed.confirmedMood;
    return Padding(
      key: const ValueKey('journal-seed-banner'),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 2),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF8E8),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0x30C78B44)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.auto_stories_outlined,
                  size: 15,
                  color: Color(0xFFB56E27),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'From your journal · $dateLabel',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF7D4E1D),
                    ),
                  ),
                ),
                if (mood != null && mood.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x26D98A12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      mood[0].toUpperCase() + mood.substring(1),
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF7D4E1D),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              seed.journalText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: Color(0xFF5D4C3B),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildJournalOpenerErrorCard() {
    final errMsg = _wsService.lastErrorMessage?.trim();
    final isError = _wsStatus == CompanionConnectionStatus.error;
    final isReplyFailed =
        _journalOpenerFailed && _wsStatus == CompanionConnectionStatus.connected;
    final title = isReplyFailed
        ? "Sol couldn't open this entry"
        : 'Sol is offline right now';
    final detail = isReplyFailed
        ? 'The language model was interrupted before Sol could start. Tap Try again, or write your own message below.'
        : (errMsg != null && errMsg.isNotEmpty)
        ? errMsg
        : isError
        ? 'Could not reach your Solace server so Sol could start from this entry. Check your connection or try again.'
        : 'Sol needs a connection to your Solace server to open this journal entry. You can reconnect or type below anytime.';
    return Center(
      key: const ValueKey('journal-opener-error-card'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Container(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF8E8),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0x38D98A12)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    isReplyFailed
                        ? Icons.auto_awesome_outlined
                        : isError
                        ? Icons.cloud_off_rounded
                        : Icons.wifi_off_rounded,
                    size: 20,
                    color: const Color(0xFFB56E27),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: _bubbleInk,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                detail,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.45,
                  color: Color(0xFF5D4C3B),
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    key: const ValueKey('journal-opener-retry'),
                    onPressed: _retryJournalOpener,
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('Try again'),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFF3DFBA),
                      foregroundColor: _bubbleInk,
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('journal-opener-connection'),
                    onPressed: _showConnectionSettingsDialog,
                    icon: const Icon(Icons.tune_rounded, size: 17),
                    label: const Text('Connection'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF7D4E1D),
                      side: const BorderSide(color: Color(0x45B56E27)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildOfflineBanner() {
    final colors = SolaceColors.from(context);
    final isError = _wsStatus == CompanionConnectionStatus.error;
    final authBlocked = _wsService.isAuthBlocked;
    final retrying = _wsService.isAutoReconnecting;
    return Padding(
      key: const ValueKey('chat-offline-banner'),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 2),
      child: Material(
        color: colors.bannerFill,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: _showConnectionSettingsDialog,
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: colors.bannerBorder),
            ),
            child: Row(
              children: [
                Icon(
                  authBlocked
                      ? Icons.lock_outline_rounded
                      : isError
                      ? Icons.cloud_off_rounded
                      : Icons.wifi_off_rounded,
                  size: 16,
                  color: colors.bannerInk,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    authBlocked
                        ? 'Sign in required to chat with Sol — tap to check connection'
                        : isError
                        ? (retrying
                              ? 'Reconnecting to your server… tap for settings'
                              : 'Connection lost — tap to reconnect')
                        : 'Offline — tap to connect to your server',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: colors.bannerInk,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('chat-offline-dismiss'),
                  icon: const Icon(Icons.close_rounded, size: 16),
                  color: colors.mutedInk,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  onPressed: () =>
                      setState(() => _offlineBannerDismissed = true),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final colors = SolaceColors.from(context);
    final conv = _chatController.activeConversation;
    final headerTitle = conv != null && conv.isPersistent
        ? conv.title
        : 'Sol';
    final statusColor = _wsStatus == CompanionConnectionStatus.connected
        ? const Color(0xFF10B981)
        : _wsStatus == CompanionConnectionStatus.connecting
        ? const Color(0xFFF59E0B)
        : colors.mutedInk.withValues(alpha: 0.45);

    return Container(
      height: 62,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: colors.headerBar,
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          const PageBackButton(),
          const SizedBox(width: 6),
          Expanded(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    headerTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF2A221B),
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                const SizedBox(width: 7),
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: statusColor,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Material(
            color: const Color(0x16B4965A),
            borderRadius: BorderRadius.circular(999),
            child: InkWell(
              key: const ValueKey('chat-call'),
              borderRadius: BorderRadius.circular(999),
              onTap: () async {
                if (!await _confirmCallWhenVoiceReadingOff()) return;
                if (!mounted) return;
                setState(() => _callActive = true);
                Navigator.of(context)
                    .push(
                      MaterialPageRoute<void>(
                        builder: (_) => CallPage(
                          safetyController: widget.safetyController,
                          profileController: widget.profileController,
                          webSocketService: _wsService,
                          audioRecorderService: _audioRecorder,
                          ttsPlaybackService: _ttsPlayback,
                          chatController: _chatController,
                        ),
                      ),
                    )
                    .then((_) {
                      if (!mounted) return;
                      setState(() => _callActive = false);
                      final conv = _chatController.activeConversation;
                      if (conv != null) {
                        setState(() {
                          _messages = conv.messages
                              .map(_Msg.fromRecord)
                              .toList();
                        });
                        _scrollDown();
                      }
                    });
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: const Color(0x2EB4965A)),
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.graphic_eq_rounded,
                      size: 17,
                      color: Color(0xFF5A4E41),
                    ),
                    SizedBox(width: 5),
                    Text(
                      'Call',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF4A3F35),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            key: const ValueKey('chat-side-panel-btn'),
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              _scaffoldKey.currentState?.openEndDrawer();
            },
            tooltip: 'Conversations & tools',
            icon: const Icon(Icons.menu_rounded, size: 23),
            style: IconButton.styleFrom(
              foregroundColor: const Color(0xFF4A3F35),
              minimumSize: const Size(42, 42),
            ),
          ),
        ],
      ),
    );
  }

  void _showConnectionSettingsDialog() {
    // A keyboard that is still open would fight the sheet for room.
    FocusManager.instance.primaryFocus?.unfocus();

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: SolaceColors.from(context).background,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            _modalSetState = setModalState;
            final isConnected =
                _wsStatus == CompanionConnectionStatus.connected;

            void sendVoiceConfig() {
              if (!isConnected) return;
              _wsService.sendSessionConfigure(
                mode: 'chat_voice_playback',
                ttsEnabled: _ttsEnabled,
                localOnlyTts: _localOnlyTts,
                voiceId: _selectedVoiceId,
                speed: _ttsSpeed,
              );
            }

            return ConnectionSheetView(
              initialHost: _wsService.host,
              initialPort: _wsService.port,
              status: _wsStatus,
              latencyMs: _lastLatencyMs,
              errorMessage: _wsService.lastErrorMessage,
              ttsEnabled: _ttsEnabled,
              voiceId: _selectedVoiceId,
              onPing: () {
                _wsService.sendPing();
                setModalState(() {});
              },
              onDisconnect: () async {
                await _wsService.disconnect();
                setModalState(() {});
                setState(() {});
              },
              onConnect: (host, port) async {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setString(CompanionServerConfig.prefKeyHost, host);
                await prefs.setInt(CompanionServerConfig.prefKeyPort, port);
                await prefs.setBool(
                  CompanionServerConfig.prefKeyTailscaleMigrated,
                  true,
                );
                _wsService.connect(customHost: host, customPort: port);
                setModalState(() {});
                setState(() {});
              },
              onTtsChanged: (value) async {
                _ttsEnabled = value;
                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool('companion_tts_enabled', value);
                sendVoiceConfig();
                setModalState(() {});
                setState(() {});
              },
              onVoiceChanged: (voiceId) async {
                _selectedVoiceId = voiceId;
                final prefs = await SharedPreferences.getInstance();
                await prefs.setString('companion_tts_voice_id', voiceId);
                sendVoiceConfig();
                setModalState(() {});
                setState(() {});
              },
            );
          },
        );
      },
    ).whenComplete(() {
      _modalSetState = null;
    });
  }

  Widget _buildChips() {
    if (_chips.isEmpty) {
      return const SizedBox.shrink();
    }
    final colors = SolaceColors.from(context);
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
        itemCount: _chips.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) => ActionChip(
          onPressed: () => _send(_chips[i]),
          label: Text(_chips[i]),
          backgroundColor: colors.isTwilight
              ? colors.surface
              : const Color(0xFFFFF9E9),
          side: BorderSide(
            color: colors.isTwilight
                ? const Color(0x667C7CE0)
                : const Color(0x8CFFB534),
          ),
          labelStyle: TextStyle(
            color: colors.isTwilight
                ? colors.ink
                : const Color(0xFF7A5B1E),
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 7),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
    );
  }

  Widget _buildInputBar() {
    final hasText = _input.text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: _isRecording
          ? _buildRecordingBar()
          : _buildNormalInputBar(hasText),
    );
  }

  Widget _buildNormalInputBar(bool hasText) {
    final colors = SolaceColors.from(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(
          color: colors.isTwilight
              ? const Color(0x457C7CE0)
              : const Color(0x42FFB534),
        ),
        boxShadow: [
          BoxShadow(
            color: colors.ink.withValues(alpha: 0.10),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: SizedBox(
        height: 54,
        child: Row(
          children: [
            Listener(
              onPointerDown: (e) {
                _pointerDownPos = e.position;
                _pointerDownTime = DateTime.now();
                HapticFeedback.selectionClick();
                _startRecording();
              },
              onPointerMove: (e) {
                if (_pointerDownPos == null || !_isRecording) return;
                final dx = e.position.dx - _pointerDownPos!.dx;
                final dy = e.position.dy - _pointerDownPos!.dy;
                setState(() {
                  _dragOffset = dx;
                  _cancelTriggered = dx < -50;
                  if (dy < -45 || dx > 60) {
                    _isLocked = true;
                  }
                });
              },
              onPointerUp: (e) {
                if (_pointerDownPos == null) return;
                if (!_isRecording) {
                  _pointerDownPos = null;
                  return;
                }
                final held = DateTime.now().difference(_pointerDownTime!);
                if (_cancelTriggered) {
                  _cancelRecording();
                } else if (_isLocked) {
                  // Remains in locked hands-free recording mode
                } else if (held < const Duration(milliseconds: 350)) {
                  // Short tap -> enter locked hands-free recording mode
                  setState(() => _isLocked = true);
                } else {
                  _sendRecording();
                }
                _pointerDownPos = null;
              },
              onPointerCancel: (e) {
                if (!_isRecording) {
                  _pointerDownPos = null;
                  return;
                }
                if (_cancelTriggered) {
                  _cancelRecording();
                } else if (!_isLocked) {
                  _cancelRecording();
                }
                _pointerDownPos = null;
              },
              child: Tooltip(
                message: 'Tap or hold to record voice reflection',
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  child: const Icon(Icons.mic_rounded, size: 22, color: _coral),
                ),
              ),
            ),
            Expanded(
              child: TextField(
                controller: _input,
                onSubmitted: _send,
                textInputAction: TextInputAction.send,
                textCapitalization: TextCapitalization.sentences,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: _bubbleInk,
                ),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 16),
                  hintText: 'Say or type anything…',
                  hintStyle: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: _faint,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: hasText ? () => _send(_input.text) : null,
                  borderRadius: BorderRadius.circular(24),
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 180),
                    opacity: hasText ? 1 : 0.35,
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          colors: [_amber, _coral],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Color(0x66E89B14),
                            blurRadius: 12,
                            offset: Offset(0, 4),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.arrow_upward_rounded,
                        size: 20,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRecordingBar() {
    return Container(
      height: 54,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: _surface,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: _cancelTriggered ? _coral : const Color(0x66FF7F50),
          width: 1.5,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x29FF7F50),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          // Cancel recording / Trash
          IconButton(
            onPressed: _cancelRecording,
            tooltip: 'Cancel recording',
            icon: const Icon(Icons.delete_outline_rounded, size: 21),
            style: IconButton.styleFrom(
              foregroundColor: const Color(0xFFD9562C),
              backgroundColor: const Color(0x1FFF7F50),
              minimumSize: const Size(38, 38),
            ),
          ),
          const SizedBox(width: 4),
          const _RecordingDot(),
          const SizedBox(width: 6),
          Text(
            _formatSeconds(_recordingSeconds),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: Color(0xFFC0441C),
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: ClipRect(
              child: _AnimatedAudioWave(amplitude: _currentAmplitude),
            ),
          ),
          const SizedBox(width: 6),
          if (!_isLocked) ...[
            Transform.translate(
              offset: Offset(_dragOffset.clamp(-30.0, 30.0), 0),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _cancelTriggered ? 'Release' : '‹ Slide',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: _cancelTriggered
                          ? const Color(0xFFD9562C)
                          : const Color(0xFF9E8A72),
                    ),
                  ),
                  const SizedBox(width: 4),
                  GestureDetector(
                    onTap: () => setState(() => _isLocked = true),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0x24FFB534),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.lock_outline_rounded,
                            size: 13,
                            color: Color(0xFF8A6A1C),
                          ),
                          SizedBox(width: 3),
                          Text(
                            'Lock',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF8A6A1C),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const ValueKey('recording-send'),
                onTap: _sendRecording,
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: [_amber, _coral],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Color(0x40E89B14),
                        blurRadius: 10,
                        offset: Offset(0, 3),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.arrow_upward_rounded,
                    size: 20,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ChatWelcome extends StatelessWidget {
  const _ChatWelcome({required this.starters, required this.onSelect});

  final List<String> starters;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ExcludeSemantics(
                  child: RepaintBoundary(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: 1),
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(seconds: 5),
                      builder: (_, t, _) => CustomPaint(
                        size: const Size(168, 116),
                        painter: _WelcomeIllustration(t),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 15),
                const Text(
                  'A MOMENT WITH SOL',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 1.6,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF89612D),
                  ),
                ),
                const SizedBox(height: 7),
                const Text(
                  'What’s on your mind?',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 29,
                    height: 1.14,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.7,
                    color: Color(0xFF3E3024),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Start wherever you are.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.45,
                    color: Color(0xFF695A49),
                  ),
                ),
                const SizedBox(height: 18),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < starters.length; i++)
                      ActionChip(
                        avatar: Icon(
                          const [
                            Icons.air_rounded,
                            Icons.nights_stay_outlined,
                            Icons.chat_bubble_outline_rounded,
                            Icons.edit_note_rounded,
                          ][i],
                          size: 17,
                          color: const Color(0xFF557251),
                        ),
                        label: Text(starters[i]),
                        onPressed: () => onSelect(starters[i]),
                        backgroundColor: _surface,
                        side: const BorderSide(color: Color(0xFFD6DCCC)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WelcomeIllustration extends CustomPainter {
  _WelcomeIllustration(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final breath = math.sin(progress * math.pi);
    final center = Offset(size.width / 2, size.height / 2);
    canvas.translate(center.dx, center.dy);
    final halo = Rect.fromCircle(
      center: const Offset(0, -7),
      radius: 51 + 6 * breath,
    );
    canvas.drawOval(
      halo,
      Paint()
        ..shader = const RadialGradient(
          colors: [Color(0xFFFFDC92), Color(0x00FFDA91)],
        ).createShader(halo),
    );
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..color = const Color(0xFFDABB84).withValues(alpha: 0.45 + 0.3 * breath);
    for (final inset in [0.0, 8.0]) {
      canvas.drawOval(
        Rect.fromCenter(
          center: const Offset(0, 31),
          width: 118 - inset * 3 + 4 * breath,
          height: 29 - inset,
        ),
        arc,
      );
    }
    canvas.drawCircle(
      const Offset(15, -21),
      16,
      Paint()..color = const Color(0xFFF6BD65),
    );
    canvas.translate(-4, 32);
    canvas.rotate(-0.065 * breath);
    final stem = Path()
      ..moveTo(0, 0)
      ..quadraticBezierTo(-4, -25, 1, -40);
    canvas.drawPath(
      stem,
      Paint()
        ..color = const Color(0xFF45654C)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 2.5,
    );
    canvas.drawPath(
      Path()
        ..moveTo(-1, -16)
        ..cubicTo(-16, -15, -26, -26, -28, -38)
        ..cubicTo(-13, -37, -4, -28, -1, -16)
        ..close(),
      Paint()..color = const Color(0xFF64875C),
    );
    canvas.drawPath(
      Path()
        ..moveTo(0, -26)
        ..cubicTo(3, -41, 14, -49, 29, -49)
        ..cubicTo(25, -35, 14, -26, 0, -26)
        ..close(),
      Paint()..color = const Color(0xFF83A16B),
    );
  }

  @override
  bool shouldRepaint(covariant _WelcomeIllustration old) =>
      old.progress != progress;
}

class _RecordingDot extends StatefulWidget {
  const _RecordingDot();

  @override
  State<_RecordingDot> createState() => _RecordingDotState();
}

class _RecordingDotState extends State<_RecordingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) {
        return Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xFFFF5238),
            boxShadow: [
              BoxShadow(
                color: const Color(
                  0xFFFF5238,
                ).withValues(alpha: 0.4 + 0.4 * _ctrl.value),
                blurRadius: 6 + 4 * _ctrl.value,
                spreadRadius: 1 * _ctrl.value,
              ),
            ],
          ),
        );
      },
    );
  }
}

class _AnimatedAudioWave extends StatefulWidget {
  final double amplitude;
  const _AnimatedAudioWave({this.amplitude = 0.0});

  @override
  State<_AnimatedAudioWave> createState() => _AnimatedAudioWaveState();
}

class _AnimatedAudioWaveState extends State<_AnimatedAudioWave>
    with SingleTickerProviderStateMixin {
  late final AnimationController _waveAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _waveAnim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth;
        // Each bar is 3px wide + 3px margin (1.5 on each side) = 6px
        final barCount = (availableWidth / 6.0).floor().clamp(4, 16);
        return AnimatedBuilder(
          animation: _waveAnim,
          builder: (_, __) {
            final t = _waveAnim.value * 2 * math.pi;
            final amp = widget.amplitude.clamp(0.0, 1.0);
            return SizedBox(
              height: 38,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: List.generate(barCount, (i) {
                  // Guaranteed normalized [0.0, 1.0] multiplier
                  final waveMod = 0.5 + 0.5 * math.sin(t + i * 0.55);
                  // Never negative, strictly clamped to fit container without overflow
                  final h = (6.0 + 24.0 * amp * waveMod).clamp(4.0, 32.0);
                  return Container(
                    margin: const EdgeInsets.symmetric(horizontal: 1.5),
                    width: 3,
                    height: h,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2),
                      gradient: const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [_amber, _coral],
                      ),
                    ),
                  );
                }),
              ),
            );
          },
        );
      },
    );
  }
}

class _VoiceBubbleContent extends StatefulWidget {
  const _VoiceBubbleContent({
    required this.duration,
    required this.isUser,
    this.audioPath,
    this.waveform,
  });

  final String duration;
  final bool isUser;
  final String? audioPath;
  final List<double>? waveform;

  @override
  State<_VoiceBubbleContent> createState() => _VoiceBubbleContentState();
}

class _VoiceBubbleContentState extends State<_VoiceBubbleContent> {
  static _VoiceBubbleContentState? _activePlayingState;

  AudioPlayer? _player;
  bool _isPlaying = false;
  double _progress = 0.0;
  Duration _currentPosition = Duration.zero;
  Duration _totalDuration = Duration.zero;
  Timer? _simulatedTimer;

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<void>? _completeSub;

  @override
  void dispose() {
    if (_activePlayingState == this) {
      _activePlayingState = null;
    }
    _simulatedTimer?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _completeSub?.cancel();
    _player?.dispose();
    super.dispose();
  }

  void _initPlayerIfNeeded() {
    if (_player != null) return;
    _player = AudioPlayer();
    _posSub = _player!.onPositionChanged.listen((pos) {
      if (!mounted) return;
      final total = _totalDuration.inMilliseconds > 0
          ? _totalDuration.inMilliseconds
          : _parseDurationMs(widget.duration);
      if (total > 0) {
        setState(() {
          _currentPosition = pos;
          _progress = (pos.inMilliseconds / total).clamp(0.0, 1.0);
        });
      }
    });

    _durSub = _player!.onDurationChanged.listen((dur) {
      if (!mounted) return;
      setState(() => _totalDuration = dur);
    });

    _completeSub = _player!.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() {
        _isPlaying = false;
        _progress = 0.0;
        _currentPosition = Duration.zero;
      });
      if (_activePlayingState == this) {
        _activePlayingState = null;
      }
    });
  }

  static int _parseDurationMs(String durationStr) {
    try {
      final parts = durationStr.split(':');
      if (parts.length == 2) {
        final m = int.parse(parts[0]);
        final s = int.parse(parts[1]);
        return math.max(1000, (m * 60 + s) * 1000);
      }
    } catch (_) {}
    return 4000;
  }

  Future<void> _togglePlay() async {
    if (_isPlaying) {
      await _pause();
    } else {
      await _play();
    }
  }

  Future<void> _play() async {
    if (_activePlayingState != null && _activePlayingState != this) {
      await _activePlayingState?._pause();
    }
    _activePlayingState = this;

    final path = widget.audioPath;
    if (path != null && File(path).existsSync()) {
      _initPlayerIfNeeded();
      try {
        await _player!.play(DeviceFileSource(path));
        if (mounted) setState(() => _isPlaying = true);
      } catch (e) {
        debugPrint('[VoiceBubble] AudioPlayer play error: $e');
        _startSimulatedPlayback();
      }
    } else {
      _startSimulatedPlayback();
    }
  }

  Future<void> _pause() async {
    _simulatedTimer?.cancel();
    _simulatedTimer = null;
    if (_player != null) {
      try {
        await _player!.pause();
      } catch (_) {}
    }
    if (_activePlayingState == this) {
      _activePlayingState = null;
    }
    if (mounted) setState(() => _isPlaying = false);
  }

  Future<void> _seekToProgress(double ratio) async {
    final clampedRatio = ratio.clamp(0.0, 1.0);
    final totalMs = _totalDuration.inMilliseconds > 0
        ? _totalDuration.inMilliseconds
        : _parseDurationMs(widget.duration);
    final targetMs = (totalMs * clampedRatio).round();

    final path = widget.audioPath;
    if (path != null && File(path).existsSync()) {
      _initPlayerIfNeeded();
      try {
        await _player!.seek(Duration(milliseconds: targetMs));
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _progress = clampedRatio;
        _currentPosition = Duration(milliseconds: targetMs);
      });
    }
  }

  void _startSimulatedPlayback() {
    _simulatedTimer?.cancel();
    setState(() {
      _isPlaying = true;
      if (_progress >= 1.0) _progress = 0.0;
    });
    final totalMs = _parseDurationMs(widget.duration);
    const intervalMs = 60;
    _simulatedTimer = Timer.periodic(const Duration(milliseconds: intervalMs), (
      timer,
    ) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final nextProgress = _progress + (intervalMs / totalMs);
      if (nextProgress >= 1.0) {
        timer.cancel();
        _simulatedTimer = null;
        setState(() {
          _isPlaying = false;
          _progress = 0.0;
        });
        if (_activePlayingState == this) {
          _activePlayingState = null;
        }
      } else {
        setState(() {
          _progress = nextProgress;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final bars = widget.waveform ?? _mockSpeechWaveform;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: _togglePlay,
          child: Container(
            width: 34,
            height: 34,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Color(0x29845014),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: Icon(
              _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 19,
              color: const Color(0xFFC07A1E),
            ),
          ),
        ),
        const SizedBox(width: 10),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (details) {
            const barWidth = 3.0;
            const spacing = 2.5;
            final totalWidth =
                bars.length * barWidth + (bars.length - 1) * spacing;
            final ratio = (details.localPosition.dx / totalWidth).clamp(
              0.0,
              1.0,
            );
            _seekToProgress(ratio);
          },
          child: SizedBox(
            height: 28,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                for (var i = 0; i < bars.length; i++) ...[
                  Container(
                    width: 3,
                    height: (4 + 20 * bars[i]).clamp(4.0, 26.0),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2),
                      color: (i / bars.length) <= _progress
                          ? const Color(0xFFFF7F50)
                          : (widget.isUser
                                ? const Color(0xFFC99B6A)
                                : const Color(0xFFD6BE98)),
                    ),
                  ),
                  if (i < bars.length - 1) const SizedBox(width: 2.5),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          _isPlaying && _currentPosition > Duration.zero
              ? '${_currentPosition.inMinutes}:${(_currentPosition.inSeconds % 60).toString().padLeft(2, '0')}'
              : widget.duration,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: widget.isUser
                ? const Color(0xFF8A5A26)
                : const Color(0xFF8A6A1C),
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.msg,
    this.highlightQuery = '',
    this.isSpeaking = false,
    this.isTranscribing = false,
    this.onCancelVoice,
    this.onReplayVoice,
    this.onRetryVoice,
    this.onLongPress,
  });

  final _Msg msg;
  final String highlightQuery;
  final bool isSpeaking;
  final bool isTranscribing;
  final VoidCallback? onCancelVoice;
  final VoidCallback? onReplayVoice;
  final VoidCallback? onRetryVoice;

  /// Long-press on the bubble, with the bubble's place on screen (only given for the person's own messages).
  final void Function(Rect anchor)? onLongPress;

  @override
  Widget build(BuildContext context) {
    final isUser = msg.isUser;
    final isVoice = msg.isVoice;
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(22),
      topRight: const Radius.circular(22),
      bottomLeft: Radius.circular(isUser ? 22 : 6),
      bottomRight: Radius.circular(isUser ? 6 : 22),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: isUser
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          Builder(
            builder: (bubbleContext) => GestureDetector(
              key: onLongPress == null ? null : ValueKey('bubble-${msg.id}'),
              behavior: HitTestBehavior.translucent,
              onLongPress: onLongPress == null
                  ? null
                  : () {
                      final box =
                          bubbleContext.findRenderObject() as RenderBox?;
                      if (box == null || !box.attached) return;
                      onLongPress!(box.localToGlobal(Offset.zero) & box.size);
                    },
              child: Container(
                constraints: const BoxConstraints(maxWidth: 256),
                padding: EdgeInsets.symmetric(
                  horizontal: isVoice ? 12 : 15,
                  vertical: isVoice ? 10 : 11,
                ),
                decoration: BoxDecoration(
                  color: isUser
                      ? (SolaceColors.from(context).isTwilight
                            ? const Color(0xFFDFDAF5)
                            : const Color(0xFFFFE2D4))
                      : (SolaceColors.from(context).isTwilight
                            ? SolaceColors.from(context).surface
                            : const Color(0xFFFFF8E8)),
                  borderRadius: radius,
                  border:
                      highlightQuery.trim().isNotEmpty &&
                          splitHighlightSegments(
                            '${msg.text} ${msg.transcription ?? ''}',
                            highlightQuery,
                          ).any((s) => s.highlighted)
                      ? Border.all(color: const Color(0xFFFFB534), width: 1.6)
                      : isUser
                      ? null
                      : Border.all(
                          color: SolaceColors.from(context).isTwilight
                              ? SolaceColors.from(context).border
                              : const Color(0x24FFB534),
                        ),
                  boxShadow: [
                    BoxShadow(
                      color: SolaceColors.from(context).ink.withValues(
                        alpha: 0.08,
                      ),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: isVoice
                    ? Column(
                        crossAxisAlignment: isUser
                            ? CrossAxisAlignment.end
                            : CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _VoiceBubbleContent(
                            duration: msg.voiceDuration,
                            isUser: isUser,
                            audioPath: msg.localAudioPath,
                            waveform: msg.waveform,
                          ),
                          if (msg.transcription != null &&
                              msg.transcription!.isNotEmpty) ...[
                            const SizedBox(height: 7),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 2,
                              ),
                              child: HighlightedText(
                                msg.transcription!,
                                query: highlightQuery,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontStyle: FontStyle.italic,
                                  fontWeight: FontWeight.w500,
                                  color: isUser
                                      ? const Color(0xFF6E4A22)
                                      : const Color(0xFF5A4A28),
                                  height: 1.35,
                                ),
                              ),
                            ),
                            if (onRetryVoice != null) ...[
                              const SizedBox(height: 6),
                              GestureDetector(
                                key: const ValueKey('voice-retry-button'),
                                onTap: onRetryVoice,
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.refresh_rounded,
                                      size: 13,
                                      color: Color(0xFF9C5422),
                                    ),
                                    SizedBox(width: 4),
                                    Text(
                                      'Try again',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        color: Color(0xFF9C5422),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ] else if (isTranscribing) ...[
                            const SizedBox(height: 7),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 2),
                              child: Row(
                                key: ValueKey('voice-transcribing-pill'),
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _PulsingDots(color: Color(0xFF9C5E30)),
                                  SizedBox(width: 7),
                                  Text(
                                    'Transcribing…',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontStyle: FontStyle.italic,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF7D4F28),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      )
                    : (!isUser && msg.isStreaming && msg.text.isEmpty)
                    ? const Row(
                        key: ValueKey('chat-typing-indicator'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _PulsingDots(color: Color(0xFFE08538)),
                          SizedBox(width: 8),
                          Text(
                            'Sol is thinking…',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF8A755B),
                            ),
                          ),
                        ],
                      )
                    : Text.rich(
                        TextSpan(
                          children: [
                            for (final seg in splitHighlightSegments(
                              msg.text,
                              highlightQuery,
                            ))
                              TextSpan(
                                text: seg.text,
                                style: seg.highlighted
                                    ? const TextStyle(
                                        backgroundColor: Color(0xFFFFD978),
                                        color: Color(0xFF3A3125),
                                        fontWeight: FontWeight.w800,
                                      )
                                    : null,
                              ),
                            if (msg.isStreaming)
                              const WidgetSpan(
                                alignment: PlaceholderAlignment.middle,
                                child: Padding(
                                  padding: EdgeInsets.only(left: 4),
                                  child: _BlinkingCursor(),
                                ),
                              ),
                          ],
                        ),
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: _bubbleInk,
                          height: 1.55,
                          letterSpacing: -0.1,
                        ),
                      ),
              ),
            ),
          ),
          if (!isUser && isSpeaking) ...[
            const SizedBox(height: 6),
            _AssistantVoicePill(isSpeaking: true, onStop: onCancelVoice),
          ] else if (!isUser && msg.audioPath != null) ...[
            const SizedBox(height: 5),
            _AssistantVoicePill(isSpeaking: false, onReplay: onReplayVoice),
          ],
          const SizedBox(height: 3),
          Text(
            msg.time,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: Color(0xFFB7A98F),
            ),
          ),
        ],
      ),
    );
  }
}

class _AssistantVoicePill extends StatelessWidget {
  const _AssistantVoicePill({
    required this.isSpeaking,
    this.onStop,
    this.onReplay,
  });

  final bool isSpeaking;
  final VoidCallback? onStop;
  final VoidCallback? onReplay;

  @override
  Widget build(BuildContext context) {
    if (isSpeaking) {
      return Material(
        color: Colors.transparent,
        child: InkWell(
          key: const Key('stop_voice_pill'),
          onTap: onStop,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF2DC),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0x40FFB534)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x0F7A5A28),
                  blurRadius: 4,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _MiniEqualizerWave(),
                SizedBox(width: 7),
                Text(
                  'Stop voice',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF8B4513),
                    letterSpacing: -0.1,
                  ),
                ),
                SizedBox(width: 5),
                Icon(
                  Icons.stop_circle_rounded,
                  size: 15,
                  color: Color(0xFFFF7F50),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const Key('listen_again_pill'),
        onTap: onReplay,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0x0C7A5A28),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0x187A5A28)),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.volume_up_rounded, size: 14, color: Color(0xFF7A6855)),
              SizedBox(width: 5),
              Text(
                'Listen',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF7A6855),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniEqualizerWave extends StatefulWidget {
  const _MiniEqualizerWave();

  @override
  State<_MiniEqualizerWave> createState() => _MiniEqualizerWaveState();
}

class _MiniEqualizerWaveState extends State<_MiniEqualizerWave>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  static bool get _isTestEnvironment =>
      Platform.environment.containsKey('FLUTTER_TEST');

  @override
  void initState() {
    super.initState();
    if (!_isTestEnvironment) {
      _controller = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 650),
      )..repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isTestEnvironment || _controller == null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          _bar(7),
          const SizedBox(width: 2),
          _bar(13),
          const SizedBox(width: 2),
          _bar(9),
          const SizedBox(width: 2),
          _bar(5),
        ],
      );
    }

    return AnimatedBuilder(
      animation: _controller!,
      builder: (context, _) {
        final t = _controller!.value;
        final h1 = 4.0 + 8.0 * math.sin(t * math.pi);
        final h2 = 5.0 + 9.0 * math.sin((t + 0.3) * math.pi);
        final h3 = 4.0 + 10.0 * math.sin((t + 0.6) * math.pi);
        final h4 = 3.5 + 7.0 * math.sin((t + 0.9) * math.pi);

        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _bar(h1),
            const SizedBox(width: 2),
            _bar(h2),
            const SizedBox(width: 2),
            _bar(h3),
            const SizedBox(width: 2),
            _bar(h4),
          ],
        );
      },
    );
  }

  Widget _bar(double height) {
    return Container(
      width: 2.2,
      height: height.clamp(3.5, 14.0),
      decoration: BoxDecoration(
        color: const Color(0xFFFF7F50),
        borderRadius: BorderRadius.circular(1.2),
      ),
    );
  }
}

class _BlinkingCursor extends StatefulWidget {
  const _BlinkingCursor();

  @override
  State<_BlinkingCursor> createState() => _BlinkingCursorState();
}

class _BlinkingCursorState extends State<_BlinkingCursor>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _ctrl,
      child: Container(
        width: 2.5,
        height: 14,
        decoration: BoxDecoration(
          color: const Color(0xFFFF7F50),
          borderRadius: BorderRadius.circular(1.5),
        ),
      ),
    );
  }
}

/// Right-aligned indicator shown while on-device Whisper transcribes a voice message.
class _LocalTranscribingBubble extends StatelessWidget {
  const _LocalTranscribingBubble();

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const ValueKey('chat-transcribing-indicator'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: const BoxDecoration(
              color: Color(0xFFFFE2D4),
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(22),
                topRight: Radius.circular(22),
                bottomLeft: Radius.circular(22),
                bottomRight: Radius.circular(6),
              ),
              boxShadow: [
                BoxShadow(
                  color: Color(0x177A5A28),
                  blurRadius: 10,
                  offset: Offset(0, 3),
                ),
              ],
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.mic_rounded, size: 15, color: Color(0xFFB35B35)),
                SizedBox(width: 7),
                Text(
                  'Transcribing voice…',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF6E4326),
                  ),
                ),
                SizedBox(width: 8),
                _PulsingDots(color: Color(0xFFB35B35)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Left-aligned assistant indicator shown after sending a message while waiting for Sol's first token.
class _SolTypingBubble extends StatelessWidget {
  const _SolTypingBubble();

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Padding(
      key: const ValueKey('chat-typing-indicator'),
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
            decoration: BoxDecoration(
              color: colors.isTwilight
                  ? colors.surface
                  : const Color(0xFFFFF8E8),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(22),
                topRight: Radius.circular(22),
                bottomLeft: Radius.circular(6),
                bottomRight: Radius.circular(22),
              ),
              border: Border.all(
                color: colors.isTwilight
                    ? colors.border
                    : const Color(0x24FFB534),
              ),
              boxShadow: [
                BoxShadow(
                  color: colors.ink.withValues(alpha: 0.08),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _PulsingDots(color: Color(0xFFE08538)),
                SizedBox(width: 8),
                Text(
                  'Sol is thinking…',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF8A755B),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Three gently pulsing dots for chat typing and voice transcription indicators.
class _PulsingDots extends StatefulWidget {
  const _PulsingDots({required this.color});

  final Color color;

  @override
  State<_PulsingDots> createState() => _PulsingDotsState();
}

class _PulsingDotsState extends State<_PulsingDots>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void initState() {
    super.initState();
    if (!CompanionServerConfig.isTestEnvironment) {
      _ctrl.repeat();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, _) {
        final t = _ctrl.value;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(3, (i) {
            final phase = (t - i * 0.2) % 1.0;
            final pulse = 0.35 + 0.65 * (0.5 - 0.5 * math.cos(phase * 2 * math.pi));
            final dy = -2.2 * (0.5 - 0.5 * math.cos(phase * 2 * math.pi));
            return Padding(
              padding: EdgeInsets.only(right: i == 2 ? 0 : 4),
              child: Transform.translate(
                offset: Offset(0, CompanionServerConfig.isTestEnvironment ? 0 : dy),
                child: Opacity(
                  opacity: CompanionServerConfig.isTestEnvironment ? 0.75 : pulse,
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: widget.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            );
          }),
        );
      },
    );
  }
}
