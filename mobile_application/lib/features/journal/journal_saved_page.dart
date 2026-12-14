import 'package:flutter/material.dart';
import '../../core/theme/typography.dart';
import '../../core/models/session_input.dart';
import '../../core/models/session_record.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/page_back_button.dart';
import '../sessions/session_controller.dart';
import 'journal_landscape.dart';
import 'session_detail_page.dart';

class JournalSavedPage extends StatelessWidget {
  const JournalSavedPage({
    required this.session,
    required this.sessionController,

    this.voiceOnly = false,
    this.onAnother,
    super.key,
  });
  final SessionRecord session;
  final SessionController sessionController;
  bool get privateOnly => session.isPrivate;
  final bool voiceOnly;
  final VoidCallback? onAnother;

  Future<void> _open(BuildContext context) async {
    bool deleted = false;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SessionDetailPage(
          session: session,
          onDelete: (entry) async {
            await sessionController.deleteSession(entry.id);
            deleted = true;
          },
          onReanalyze: sessionController.reanalyze,
          onReview: sessionController.reviewReading,
        ),
      ),
    );
    if (deleted && context.mounted) _finish(context);
  }

  void _finish(BuildContext context) {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.popUntil((route) => route.isFirst);
    } else {
      onAnother?.call();
    }
  }

  String get _pendingNote =>
      'Saved on this phone. Local transcription resumes when models and permission are available. Audio is deleted after processing.';

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final local = MaterialLocalizations.of(context);
    final time = session.createdAt.toLocal();
    final type = switch (session.mode) {
      CaptureMode.text => 'Text',
      CaptureMode.voice => 'Voice',
      CaptureMode.video => voiceOnly ? 'Voice' : 'Video',
    };
    final words = session.text ?? '';
    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const PageBackButton(),
                      Icon(
                        Icons.check_circle_rounded,
                        color: colors.ink,
                        size: 21,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Saved to your journal',
                          key: const ValueKey('journal-saved'),
                          style: TextStyle(
                            color: colors.ink,
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(18),
                            child: AspectRatio(
                              aspectRatio: 370 / 99,
                              child: JournalLandscape(
                                scene: JournalScene.at(time),
                              ),
                            ),
                          ),
                          const SizedBox(height: 22),
                          Text(
                            local.formatFullDate(time),
                            style: TextStyle(
                              fontFamily: solaceDisplayFamily,
                              fontSize: 24,
                              color: colors.ink,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '${local.formatTimeOfDay(TimeOfDay.fromDateTime(time), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))} · $type',
                            style: TextStyle(color: colors.mutedInk),
                          ),
                          const SizedBox(height: 22),
                          if (words.isNotEmpty)
                            Text(
                              words,
                              key: const ValueKey('journal-transcript'),
                              style: TextStyle(
                                color: colors.ink,
                                fontFamily: solaceDisplayFamily,
                                fontSize: 19,
                                height: 1.55,
                              ),
                            ),
                          const SizedBox(height: 18),
                          if (privateOnly)
                            const Row(
                              children: [
                                Icon(Icons.lock_outline_rounded, size: 17),
                                SizedBox(width: 6),
                                Text('Private'),
                              ],
                            ),
                          if (privateOnly || session.awaitingRecording)
                            Padding(
                              key: session.awaitingRecording && words.isEmpty
                                  ? const ValueKey('journal-waiting')
                                  : null,
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                privateOnly
                                    ? 'Written down on this phone. Nothing was sent anywhere.'
                                    : _pendingNote,
                                key: const ValueKey('journal-saved-note'),
                                style: TextStyle(
                                  color: colors.mutedInk,
                                  height: 1.5,
                                ),
                              ),
                            )
                          else
                            Material(
                              color: colors.surface,
                              borderRadius: BorderRadius.circular(16),
                              child: ListTile(
                                key: const ValueKey('journal-see-reading'),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                title: Text(
                                  session.reading == null
                                      ? 'View journal entry'
                                      : 'See how it read',
                                ),
                                trailing: const Icon(
                                  Icons.chevron_right_rounded,
                                ),
                                onTap: () => _open(context),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  FilledButton(
                    key: const ValueKey('journal-done'),
                    onPressed: () => _finish(context),
                    child: const Text('Done'),
                  ),
                  if (onAnother != null)
                    TextButton(
                      key: const ValueKey('journal-another'),
                      onPressed: onAnother,
                      child: const Text('Record another'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
