import 'package:flutter/material.dart';

import '../../domain/personalization/personal_calibration.dart';

import '../../core/models/chat_conversation_record.dart';
import '../../core/models/memory_moment.dart';
import '../../core/models/session_input.dart';
import '../../domain/memory/moment_entry.dart';
import '../memory/keep_moment.dart';
import '../../core/models/session_record.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/page_back_button.dart';
import 'emotion_reading_card.dart';
import 'reading_status.dart';
import 'reading_timeline_view.dart';

class SessionDetailPage extends StatefulWidget {
  const SessionDetailPage({
    required this.session,
    this.onDelete,
    this.onReanalyze,
    this.onReview,
    this.onChatAbout,
    this.existingChat,
    this.onContinueChat,
    this.personalization,
    super.key,
  });

  final PersonalPatternProfile? personalization;

  final SessionRecord session;

  /// When given, the person can open a new Sol-initiated chat about this entry.
  final void Function(SessionRecord session)? onChatAbout;

  /// Most recent persisted conversation linked to this journal entry, if any.
  final ChatConversationRecord? existingChat;

  /// When given alongside [existingChat], resumes that conversation by ID.
  final void Function(String conversationId)? onContinueChat;

  /// When given, the entry can be deleted from here. Called once the person has
  /// confirmed; the page closes afterwards.
  final Future<void> Function(SessionRecord session)? onDelete;

  /// When given, an entry with no model reading (an older entry, or one made without the server) can be
  /// read now. Returns the updated entry, or null when no reading could be made.
  final Future<SessionRecord?> Function(SessionRecord session)? onReanalyze;

  /// When given, the person can confirm, correct, or skip the entry's mood reading.
  final Future<SessionRecord?> Function(
    String sessionId, {
    required MoodReviewStatus status,
    String? correctedMood,
  })?
  onReview;

  @override
  State<SessionDetailPage> createState() => _SessionDetailPageState();
}

class _SessionDetailPageState extends State<SessionDetailPage> {
  late SessionRecord session = widget.session;
  bool _reading = false;

  Future<void> Function(SessionRecord session)? get onDelete => widget.onDelete;

  static const _ink = Color(0xFF3A3125);
  static const _softInk = Color(0xFF8A7A61);
  static const _warm = Color(0xFFFFB534);

  Widget _readingSection() {
    if (session.awaitingRecording) {
      return Container(
        key: const ValueKey('entry-waiting'),
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF6E2),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: const Color(0xFFF6E4C8)),
        ),
        child: const Text(
          'Kept on your phone. It is written down and read when the companion '
          'server is reachable, then deleted from your phone.',
          style: TextStyle(
            fontSize: 14,
            height: 1.5,
            fontWeight: FontWeight.w600,
            color: _ink,
          ),
        ),
      );
    }
    final r = session.reading;
    if (r != null) {
      final card = EmotionReadingCard(
        reading: r,
        review: session.moodReview,
        provenance: session.moodProvenance,
        userPickedMood: session.mood,
        personalization: widget.personalization,
        onReview: widget.onReview == null
            ? null
            : (choice) async {
                final updated = await widget.onReview!(
                  session.id,
                  status: choice.status,
                  correctedMood: choice.correctedMood,
                );
                if (mounted && updated != null) {
                  setState(() => session = updated);
                }
              },
      );
      if (!ReadingTimelineView.shows(r)) return card;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          card,
          const SizedBox(height: 14),
          ReadingTimelineView(reading: r, transcript: session.text),
        ],
      );
    }
    final canRead =
        widget.onReanalyze != null &&
        (session.text?.trim().isNotEmpty ?? false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const NoReadingCard(),
        if (canRead)
          TextButton(
            key: const ValueKey('reanalyze'),
            onPressed: _reading ? null : _reanalyze,
            child: Text(_reading ? 'Reading…' : 'Read this entry now'),
          ),
      ],
    );
  }

  Future<void> _reanalyze() async {
    setState(() => _reading = true);
    final updated = await widget.onReanalyze!(session);
    final why = updated == null
        ? await explainNoReading()
        : null; // what is actually in the way, not a guess
    if (!mounted) return;
    setState(() {
      _reading = false;
      if (updated != null) session = updated;
    });
    if (updated == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(why!), behavior: SnackBarBehavior.floating),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final modeLabel = switch (session.mode) {
      CaptureMode.text => 'Text check-in',
      CaptureMode.voice => 'Voice check-in',
      CaptureMode.video => 'Video check-in',
    };
    final date = MaterialLocalizations.of(
      context,
    ).formatMediumDate(session.createdAt);
    final time = MaterialLocalizations.of(
      context,
    ).formatTimeOfDay(TimeOfDay.fromDateTime(session.createdAt));

    final colors = SolaceColors.from(context);
    return Scaffold(
      backgroundColor: colors.background,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [colors.background, colors.subtleSurface],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                // Same 22px inset as the main pages, so cards line up app-wide.
                padding: const EdgeInsets.fromLTRB(22, 8, 22, 4),
                child: Row(
                  children: [
                    const PageBackButton(),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$date · $time',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: _ink,
                            ),
                          ),
                          Text(
                            modeLabel,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: _softInk,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFF6E0),
                        borderRadius: BorderRadius.circular(99),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0x1F7A5A28),
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _modeIcon(session.mode),
                            size: 15,
                            color: const Color(0xFFC98A2E),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            modeLabel.toUpperCase(),
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6,
                              color: Color(0xFFA97410),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 8, 22, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _readingSection(),
                      const SizedBox(height: 18),
                      if (session.text?.trim().isNotEmpty ?? false) ...[
                        const Text(
                          'Your words',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: _ink,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFFDF6),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: const Color(0x4DE2C185)),
                            boxShadow: [
                              BoxShadow(
                                color: const Color(0x1F96641E),
                                blurRadius: 16,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '“',
                                style: TextStyle(
                                  fontSize: 34,
                                  height: 0.6,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0x66FFB534),
                                ),
                              ),
                              Text(
                                session.text!.trim(),
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF483523),
                                  height: 1.55,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (KeepMoment.available || widget.onChatAbout != null) ...[
                          const SizedBox(height: 12),
                          _entryActions(context),
                        ],
                        const SizedBox(height: 18),
                      ],
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: _warm.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: _warm.withValues(alpha: 0.30),
                          ),
                        ),
                        child: const Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              color: Color(0xFFA97410),
                              size: 20,
                            ),
                            SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Reflections, not diagnoses. Model signals may be incomplete.',
                                style: TextStyle(
                                  color: Color(0xFF8A6112),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (onDelete != null) ...[
                        const SizedBox(height: 14),
                        Center(
                          child: TextButton.icon(
                            key: const ValueKey('delete-entry'),
                            onPressed: () => _confirmDelete(context),
                            style: TextButton.styleFrom(
                              foregroundColor: const Color(0xFFB5503C),
                            ),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                            ),
                            label: const Text(
                              'Delete this entry',
                              style: TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entryActions(BuildContext context) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        if (KeepMoment.available) _keepButton(context),
        if (widget.onChatAbout != null) _chatAboutButton(context),
      ],
    );
  }

  Widget _chatAboutButton(BuildContext context) {
    final existing = widget.existingChat;
    final canContinue = existing != null && widget.onContinueChat != null;
    return Tooltip(
      message: canContinue
          ? 'Continue your last chat about this entry, or start a new one'
          : 'Start a conversation with Sol about this entry',
      child: FilledButton.icon(
        key: const ValueKey('chat-about-entry'),
        onPressed: canContinue
            ? () => _showJournalChatChoiceSheet(context, existing)
            : () => widget.onChatAbout!(session),
        style: FilledButton.styleFrom(
          backgroundColor: const Color(0xFFFF8B3D),
          foregroundColor: Colors.white,
        ),
        icon: Icon(
          canContinue
              ? Icons.forum_outlined
              : Icons.chat_bubble_outline_rounded,
          size: 17,
        ),
        label: Text(
          canContinue ? 'Continue last chat' : 'Chat about it',
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
    );
  }

  Future<void> _showJournalChatChoiceSheet(
    BuildContext context,
    ChatConversationRecord existing,
  ) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFFFFFDF7),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => SafeArea(
        key: const ValueKey('journal-chat-choice-sheet'),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0x337D4E1D),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'You already talked about this',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF3A3125),
                ),
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF6E7),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0x28B56E27)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            existing.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF46382A),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          existing.dateStr,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF8B7A67),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      existing.preview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: Color(0xFF6B5D4D),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('journal-chat-continue'),
                  onPressed: () => Navigator.of(sheetCtx).pop('continue'),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFFF8B3D),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  icon: const Icon(Icons.forum_outlined, size: 18),
                  label: const Text(
                    'Continue last chat',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const ValueKey('journal-chat-start-new'),
                  onPressed: () => Navigator.of(sheetCtx).pop('new'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF7D4E1D),
                    side: const BorderSide(color: Color(0x45B56E27)),
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  icon: const Icon(Icons.add_comment_outlined, size: 18),
                  label: const Text(
                    'Start a new chat',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Any earlier chats about this entry stay in your Chat history.',
                style: TextStyle(
                  fontSize: 12,
                  color: Color(0xFF8B7A67),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'continue') {
      widget.onContinueChat!(existing.id);
    } else if (choice == 'new') {
      widget.onChatAbout!(session);
    }
  }

  /// Offers to keep something from this entry as a moment: no model involved, so it cannot fail.
  Widget _keepButton(BuildContext context) {
    final text = session.text!.trim();
    return Tooltip(
      message: KeepMoment.isKept(session.id)
          ? 'Keep another moment from this entry'
          : 'Save this entry as a warm moment',
      child: OutlinedButton.icon(
        key: const ValueKey('keep-moment'),
        onPressed: () async {
          await KeepMoment.open(
            context,
            MomentEntry(
              text: text,
              source: text.length > 80
                  ? MomentSource.journal
                  : MomentSource.checkIn,
              sourceRef: session.id,
              at: session.createdAt,
              moodWord: session.effectiveMood,
              reading: session.reading,
            ),
          );
          if (mounted) setState(() {});
        },
        icon: Icon(
          KeepMoment.isKept(session.id)
              ? Icons.check_rounded
              : Icons.auto_awesome_rounded,
          size: 17,
        ),
        label: Text(
          KeepMoment.isKept(session.id)
              ? 'Kept as a moment'
              : 'Keep as a moment',
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this entry?'),
        content: const Text(
          'It is removed from this phone, along with any moment that came from '
          'it. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            key: const ValueKey('delete-entry-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true || !context.mounted) return;
    await onDelete!(session);
    if (context.mounted) Navigator.of(context).maybePop();
  }

  IconData _modeIcon(CaptureMode mode) {
    return switch (mode) {
      CaptureMode.text => Icons.chat_bubble_outline_rounded,
      CaptureMode.voice => Icons.graphic_eq_rounded,
      CaptureMode.video => Icons.videocam_outlined,
    };
  }
}
