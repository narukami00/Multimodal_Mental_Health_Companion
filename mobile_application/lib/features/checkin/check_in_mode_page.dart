import 'package:flutter/material.dart';

import '../journal/journal_ui.dart';
import '../../core/theme/typography.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/models/session_input.dart';
import '../../core/widgets/page_back_button.dart';
import '../../data/repositories/in_memory_consent_repository.dart';
import '../art/checkin_art.dart';
import '../consent/consent_controller.dart';
import '../journal/journal_capture_page.dart';
import '../profile/profile_controller.dart';
import '../safety/safety_controller.dart';
import '../sessions/session_controller.dart';
import 'text_check_in_page.dart';

class CheckInModePage extends StatelessWidget {
  /// What the person has agreed to; set once at start-up. Without it every recording asks again.
  static ConsentController? consent;

  const CheckInModePage({
    required this.sessionController,
    required this.safetyController,
    this.profileController,
    super.key,
  });

  final SessionController sessionController;
  final SafetyController safetyController;
  final ProfileController? profileController;

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Scaffold(
      body: JournalBackdrop(
        tint: JournalTint.text,
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: PageBackButton(),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    'How would you like to journal?',
                    style: TextStyle(
                      fontFamily: solaceDisplayFamily,
                      fontSize: 30,
                      height: 1.12,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -.4,
                      color: colors.ink,
                    ),
                  ),
                  const SizedBox(height: 24),
                  _Enter(
                    index: 0,
                    child: _ModeTile(
                      kind: CheckInKind.text,
                      title: 'Text',
                      description: "Write at your own pace",
                      onTap: () => _openText(context),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _Enter(
                    index: 1,
                    child: _ModeTile(
                      kind: CheckInKind.voice,
                      title: 'Voice',
                      description: 'Speak without the camera',
                      onTap: () => _openJournal(context, CaptureMode.voice),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _Enter(
                    index: 2,
                    child: _ModeTile(
                      kind: CheckInKind.video,
                      title: 'Video',
                      description: 'Speak with a camera preview',
                      onTap: () => _openJournal(context, CaptureMode.video),
                    ),
                  ),
                  const SizedBox(height: 26),

                  if (profileController != null) ...[
                    Center(
                      child: TextButton.icon(
                        onPressed: () => _rest(context),
                        icon: const Icon(Icons.bedtime_outlined),
                        label: const Text('Rest today instead'),
                      ),
                    ),
                    Text(
                      'Marks today as rest. No entry is created.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: colors.mutedInk, fontSize: 13),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _rest(BuildContext context) async {
    bool busy = false;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => PopScope(
          canPop: !busy,
          child: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Rest today?',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 10),
                  const Text('Marks today as rest. No entry is created.'),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    children: [
                      TextButton(
                        onPressed: busy ? null : () => Navigator.pop(sheet),
                        child: const Text('Go back'),
                      ),
                      FilledButton(
                        onPressed: busy
                            ? null
                            : () async {
                                if (busy) return;
                                update(() => busy = true);
                                try {
                                  await profileController!.declareRestDay(
                                    DateTime.now(),
                                  );
                                  if (sheet.mounted) {
                                    Navigator.of(
                                      sheet,
                                    ).popUntil((route) => route.isFirst);
                                  }
                                } catch (_) {
                                  if (!context.mounted) return;
                                  update(() => busy = false);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Could not confirm your rest day.',
                                      ),
                                    ),
                                  );
                                }
                              },
                        child: Text(busy ? 'Saving...' : 'Mark as rest'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openText(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TextCheckInPage(
          sessionController: sessionController,
          safetyController: safetyController,
          profileController: profileController,
        ),
      ),
    );
  }

  /// Voice and video check-ins are JOURNAL entries: you talk to yourself, nobody replies, and the
  /// recording becomes a transcript with its emotion reading. (The live conversation with Sol is
  /// the separate Call, opened from chat.)
  void _openJournal(BuildContext context, CaptureMode mode) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => JournalCapturePage(
          mode: mode,
          sessionController: sessionController,
          safetyController: safetyController,
          profileController: profileController,
          consentController:
              consent ??
              ConsentController(repository: InMemoryConsentRepository()),
        ),
      ),
    );
  }
}

/// Fades and slides a tile up a beat after the one before it.
class _Enter extends StatelessWidget {
  const _Enter({required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (journalMotionOff(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      // Quick, so the cards are there as the page settles instead of arriving after it.
      duration: Duration(milliseconds: 240 + index * 50),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: 0.35 + 0.65 * t,
        child: Transform.translate(
          offset: Offset(0, (1 - t) * 10),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

class _ModeTile extends StatelessWidget {
  const _ModeTile({
    required this.kind,
    required this.title,
    required this.description,
    required this.onTap,
  });

  final CheckInKind kind;
  final String title;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(22),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 68,
                child: CheckInArt(kind: kind, radius: 16),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        color: colors.ink,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      description,
                      style: TextStyle(fontSize: 13.5, color: colors.mutedInk),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: colors.mutedInk),
            ],
          ),
        ),
      ),
    );
  }
}
