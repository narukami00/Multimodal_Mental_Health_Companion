import 'dart:io';
import 'package:image_picker/image_picker.dart';

import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/models/consent.dart';
import '../profile/edge_setting.dart';
import '../../services/check_in_reminder_service.dart';
import '../checkin/check_in_mode_page.dart';
import '../consent/consent_controller.dart';
import 'onboarding_choices.dart';
import '../art/checkin_art.dart';
import '../../data/contracts/onboarding_repository.dart';
import '../profile/country_picker.dart';
import '../profile/profile_controller.dart';
import '../profile/sleep_hours_settings.dart';
import '../footprint/phone_patterns_controller.dart';
import 'onboarding_art.dart';
import '../account/account_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/constants/companion_server_config.dart';
import '../../services/companion_auth.dart';
import '../../services/pairing_key_store.dart';
import '../../services/account_service.dart';
import '../chat/connection_sheet.dart';
import '../chat/pairing_qr_scanner_page.dart';

/// First-run onboarding. Pages that only describe the app were kept to two (a welcome and a short
/// "before you start"); every other page asks for one real choice, and its controls are the page.
class OnboardingFlow extends StatefulWidget {
  const OnboardingFlow({
    required this.repository,
    required this.profileController,
    required this.onComplete,
    this.consent,
    this.phonePatterns,
    this.scheduleReminder,
    super.key,
  });

  /// Lets the "what may Solace notice" page offer reading screen time. Without one, that switch is left out.
  final PhonePatternsController? phonePatterns;

  /// Where the voice and face choices are recorded. Defaults to the app's own; without one the page is left out.
  final ConsentController? consent;

  /// Turns the daily reminder on at the given minute (asking for notification permission) and says whether it worked.
  final Future<bool> Function(int minutes)? scheduleReminder;

  final OnboardingRepository repository;
  final ProfileController profileController;
  final VoidCallback onComplete;

  @override
  State<OnboardingFlow> createState() => _OnboardingFlowState();
}

class _OnboardingFlowState extends State<OnboardingFlow> {
  static const _pageCount = 8;

  /// The ways to check in, where voice and video access is chosen or declined.
  static const _mediaPage = 1;

  /// "What may Solace notice": voice and face for someone who chose media, and phone patterns for anyone.
  static const _readingPage = 2;

  /// Optional downloads for voice, video or on-device readings.
  static const _modelsPage = 3;

  /// The optional daily reminder.
  static const _reminderPage = 4;

  /// Where the sleep question sits.
  static const _sleepPage = 5;

  /// Name and country, both optional.
  static const _aboutPage = 6;

  ConsentController? get _consent => widget.consent ?? CheckInModePage.consent;

  /// Whether [page] is part of this person's onboarding: the voice and video pages are skipped for someone who chose text.
  bool _shows(int page) {
    if (page == _readingPage) return _consent != null;
    if (page == _modelsPage) {
      return widget.repository.usesMedia == true ||
          (_consent?.isGranted(ConsentKey.emotionEstimate) ?? false);
    }
    return true;
  }

  late bool _media;
  bool _moving = false;
  late int _currentPage;
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    _currentPage = widget.repository.currentPage
        .clamp(0, _pageCount - 1)
        .toInt();
    _media = widget.repository.usesMedia ?? false;
    if (!_shows(_currentPage)) _currentPage = _mediaPage;
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _next() => _move(1);

  Future<void> _move(int direction, {bool saveChoice = false}) async {
    if (_moving) return;
    _moving = true;
    FocusScope.of(context).unfocus();
    try {
      if (saveChoice) {
        await widget.repository.setMediaPreference(enabled: _media);
        if (!mounted) return;
      }
      if (direction > 0 && _currentPage == _pageCount - 1) {
        await widget.repository.complete();
        if (mounted) widget.onComplete();
        return;
      }
      var next = _currentPage + direction;
      while (next >= 0 && next < _pageCount && !_shows(next)) {
        next += direction;
      }
      if (next < 0 || next >= _pageCount) return;
      await widget.repository.setCurrentPage(next);
      if (mounted) setState(() => _currentPage = next);
    } finally {
      _moving = false;
    }
  }

  /// Offers the daily reminder: a time, then notification permission. Nothing is claimed unless it was really set.
  Future<void> _setReminder() async {
    final profile = widget.profileController.profile;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: (profile.reminderMinutes ~/ 60) % 24,
        minute: profile.reminderMinutes % 60,
      ),
      helpText: 'Check-in reminder time',
    );
    if (picked == null || !mounted) return;
    final minutes = picked.hour * 60 + picked.minute;
    var worked = false;
    try {
      worked = await (widget.scheduleReminder ?? _scheduleReal)(minutes);
    } catch (_) {}
    if (worked) {
      await widget.profileController.setReminderMinutes(minutes);
      await widget.profileController.setReminderEnabled(true);
    }
    if (!mounted) return;
    if (!worked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'No reminder set. Notifications are off for Solace; turn them on in Settings.',
          ),
        ),
      );
    }
    await _next();
  }

  Future<bool> _scheduleReal(int minutes) async {
    final service = CheckInReminderService.instance;
    if (!await service.requestPermission()) return false;
    final name = widget.profileController.profile.displayName;
    return (await service.scheduleDaily(
      minutesPastMidnight: minutes,
      displayName: name,
    )).isScheduled;
  }

  /// Keeps the name if they typed one, then moves on. Leaving it empty is fine.
  Future<void> _saveName() async {
    final name = _name.text.trim();
    if (name.isNotEmpty) {
      await widget.profileController.saveIdentity(displayName: name);
    }
    if (mounted) await _next();
  }

  /// Asks for sleep hours. Dismissing either picker saves nothing and stays on
  /// the page, so the person can still choose or skip.
  Future<void> _chooseSleep() async {
    final window = await pickSleepWindow(context);
    if (window == null || !mounted) return;
    await widget.profileController.setSleepHours(
      startMinutes: window.startMinutes,
      endMinutes: window.endMinutes,
    );
    if (mounted) await _next();
  }

  /// Declining is an answer, so it is recorded and the page moves on.
  Future<void> _skipSleep() async {
    await widget.profileController.skipSleepHours();
    if (mounted) await _next();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _currentPage == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _currentPage > 0) _move(-1);
      },
      child: Scaffold(
        backgroundColor: SolaceColors.from(context).isTwilight
            ? SolaceColors.from(context).background
            : const Color(0xFFFFFBF2),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                children: [
                  _TopBar(
                    onBack: _currentPage == 0 ? null : () => _move(-1),
                    step: [
                      for (var p = 0; p <= _currentPage; p++)
                        if (_shows(p)) p,
                    ].length,
                    steps: [
                      for (var p = 0; p < _pageCount; p++)
                        if (_shows(p)) p,
                    ].length,
                    onSkip: _currentPage == _pageCount - 1
                        ? null
                        : _currentPage == _sleepPage
                        ? _skipSleep
                        : _currentPage == _mediaPage
                        ? () {
                            // Skip keeps the last confirmed choice, never the uncommitted selection.
                            _media = widget.repository.usesMedia ?? false;
                            _next();
                          }
                        : _next,
                  ),
                  Expanded(
                    // Build only the current step. Hidden steps never receive focus or get persisted.
                    child: KeyedSubtree(
                      key: ValueKey(_currentPage),
                      child: <Widget>[
                        const _WelcomePage(),
                        _WaysToCheckInPage(
                          media: _media,
                          onChanged: (value) {
                            if (!_moving) setState(() => _media = value);
                          },
                        ),
                        _ReadingPage(
                          consent: _consent,
                          phonePatterns: widget.phonePatterns,
                          showMedia: widget.repository.usesMedia == true,
                        ),
                        _ModelsPage(),
                        _ReminderPage(controller: widget.profileController),
                        _SleepPage(controller: widget.profileController),
                        _AboutPage(
                          controller: widget.profileController,
                          field: _name,
                          onDone: _saveName,
                        ),
                        _BeforeYouStartPage(profile: widget.profileController),
                      ][_currentPage],
                    ),
                  ),
                  _BottomControls(
                    currentPage: _currentPage,
                    pageCount: _pageCount,
                    mediaPage: _mediaPage,
                    sleepPage: _sleepPage,
                    namePage: _aboutPage,
                    reminderPage: _reminderPage,
                    onSetReminder: _setReminder,
                    onSaveName: _saveName,
                    onNext: _next,
                    onChooseMedia: () => _move(1, saveChoice: true),
                    onChooseSleep: _chooseSleep,
                    onSkipSleep: _skipSleep,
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

/// A plain step counter and Skip. The step count replaces the row of dots.
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.step,
    required this.steps,
    required this.onBack,
    required this.onSkip,
  });

  final int step;
  final int steps;
  final VoidCallback? onBack;
  final VoidCallback? onSkip;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 12, 0),
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              tooltip: 'Previous step',
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
            ),
          Text(
            '$step of $steps',
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.mutedInk,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: steps == 0 ? 0 : step / steps,
                minHeight: 4,
                backgroundColor: const Color(0xFFF0E6D2),
                color: AppColors.amber,
              ),
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(
            width: 64,
            height: 48,
            child: onSkip == null
                ? null
                : TextButton(
                    onPressed: onSkip,
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.mutedInk,
                      textStyle: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    child: const Text('Skip'),
                  ),
          ),
        ],
      ),
    );
  }
}

class _PrimaryCtaButton extends StatelessWidget {
  const _PrimaryCtaButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: FilledButton(onPressed: onPressed, child: Text(label)),
  );
}

class _QuietButton extends StatelessWidget {
  const _QuietButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: AppColors.mutedInk,
      textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
    ),
    child: Text(label),
  );
}

class _BottomControls extends StatelessWidget {
  const _BottomControls({
    required this.currentPage,
    required this.pageCount,
    required this.mediaPage,
    required this.sleepPage,
    required this.namePage,
    required this.reminderPage,
    required this.onSetReminder,
    required this.onSaveName,
    required this.onNext,
    required this.onChooseMedia,
    required this.onChooseSleep,
    required this.onSkipSleep,
  });

  final int currentPage;
  final int pageCount;
  final int mediaPage;
  final int sleepPage;
  final int namePage;
  final int reminderPage;
  final VoidCallback onSetReminder;
  final VoidCallback onSaveName;
  final VoidCallback onNext;
  final VoidCallback onChooseMedia;
  final VoidCallback onChooseSleep;
  final VoidCallback onSkipSleep;

  @override
  Widget build(BuildContext context) {
    final Widget controls;
    if (currentPage == mediaPage) {
      controls = _PrimaryCtaButton(label: 'Continue', onPressed: onChooseMedia);
    } else if (currentPage == reminderPage) {
      controls = Column(
        children: [
          _PrimaryCtaButton(label: 'Set a reminder', onPressed: onSetReminder),
          const SizedBox(height: 4),
          _QuietButton(label: 'Not now', onPressed: onNext),
        ],
      );
    } else if (currentPage == namePage) {
      controls = _PrimaryCtaButton(
        label: 'Continue on this device',
        onPressed: onSaveName,
      );
    } else if (currentPage == sleepPage) {
      controls = Column(
        children: [
          _PrimaryCtaButton(
            label: 'Set my sleep hours',
            onPressed: onChooseSleep,
          ),
          const SizedBox(height: 4),
          _QuietButton(label: 'Skip for now', onPressed: onSkipSleep),
        ],
      );
    } else {
      controls = _PrimaryCtaButton(
        label: currentPage == 0
            ? 'Get started'
            : currentPage == pageCount - 1
            ? 'Start checking in'
            : 'Continue',
        onPressed: onNext,
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
      child: controls,
    );
  }
}

/// The page frame: an optional picture, then a left-aligned title, a short paragraph and the page's own controls.
class _OnboardingPage extends StatelessWidget {
  const _OnboardingPage({
    required this.title,
    required this.body,
    this.illustration,
    this.extra,
  });

  final Widget? illustration;
  final String title;
  final String body;
  final Widget? extra;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 10 * (1 - t)),
          child: child,
        ),
      ),
      // The content sits in the middle of the space between the progress bar and the buttons, so short pages
      // do not leave one large gap above the buttons.
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: (constraints.maxHeight - 32).clamp(
                0.0,
                double.infinity,
              ),
            ),
            child: _content(context),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (illustration != null) ...[
          illustration!,
          const SizedBox(height: 28),
        ],
        Text(
          title,
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
            height: 1.15,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.4,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          body,
          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
            color: AppColors.mutedInk,
            height: 1.5,
            fontSize: 15,
          ),
        ),
        if (extra != null) ...[const SizedBox(height: 22), extra!],
      ],
    );
  }
}

/// A faithful preview of the real reminder: the same title, question and reply field the phone shows.
class _NotificationPreview extends StatelessWidget {
  const _NotificationPreview();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFF0E6D2)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              CircleAvatar(
                radius: 11,
                backgroundColor: AppColors.amber,
                child: Icon(
                  Icons.wb_sunny_rounded,
                  size: 13,
                  color: Colors.white,
                ),
              ),
              SizedBox(width: 8),
              Text(
                'Solace',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              Text(
                '  ·  9:00 PM',
                style: TextStyle(fontSize: 12.5, color: AppColors.mutedInk),
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text(
            'How are you, in one word?',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: const Color(0xFFF7F2E8),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Row(
              children: [
                Expanded(
                  child: Text(
                    'One word is enough',
                    style: TextStyle(fontSize: 14, color: AppColors.mutedInk),
                  ),
                ),
                Icon(Icons.send_rounded, size: 18, color: AppColors.coral),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A 24-hour strip, noon to noon, with the night shaded: the person's own hours once saved, otherwise an example.
class _NightStrip extends StatelessWidget {
  const _NightStrip({required this.controller});

  final ProfileController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final saved = controller.profile.sleepWindowFor(weekend: false);
        final start = saved?.startMinutes ?? 23 * 60 + 30;
        final end = saved?.endMinutes ?? 7 * 60;
        // Positions on a noon-to-noon axis, so a night that crosses midnight is one block.
        double pos(int minutes) =>
            ((minutes - 12 * 60) % (24 * 60)) / (24 * 60);
        final from = pos(start);
        var to = pos(end);
        if (to <= from) to += 1;
        String label(int m) =>
            TimeOfDay(hour: m ~/ 60, minute: m % 60).format(context);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LayoutBuilder(
              builder: (context, c) => SizedBox(
                height: 54,
                child: Stack(
                  children: [
                    Positioned.fill(
                      top: 14,
                      bottom: 14,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(99),
                          gradient: const LinearGradient(
                            colors: [
                              Color(0xFFFFE3B0),
                              Color(0xFFFFF3DA),
                              Color(0xFFFFE3B0),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: c.maxWidth * from,
                      width: c.maxWidth * (to.clamp(0.0, 1.0) - from),
                      top: 14,
                      bottom: 14,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xFF3E4C7A),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: const Center(
                          child: Icon(
                            Icons.nightlight_round,
                            size: 15,
                            color: Color(0xFFFFE3B0),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Noon',
                  style: TextStyle(fontSize: 12, color: AppColors.mutedInk),
                ),
                Text(
                  'Midnight',
                  style: TextStyle(fontSize: 12, color: AppColors.mutedInk),
                ),
                Text(
                  'Noon',
                  style: TextStyle(fontSize: 12, color: AppColors.mutedInk),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              saved == null
                  ? 'For example, ${label(start)} to ${label(end)}.'
                  : 'Saved: ${label(start)} to ${label(end)}.',
              style: const TextStyle(
                fontSize: 14,
                color: AppColors.ink,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// One crisp editorial row: subtle icon, bold title, concise detail.
class _Note extends StatelessWidget {
  const _Note({
    required this.icon,
    required this.color,
    required this.title,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 20, color: color),
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: AppColors.ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: const TextStyle(
                    color: AppColors.mutedInk,
                    fontSize: 12.8,
                    height: 1.42,
                    fontWeight: FontWeight.w600,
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

class _WelcomePage extends StatelessWidget {
  const _WelcomePage();

  @override
  Widget build(BuildContext context) {
    return const _OnboardingPage(
      illustration: OnboardingForestScene(),
      title: 'Hi, this is Solace.',
      body:
          'A private journal for how you are doing. Write a line, speak, or record a short video. '
          'Missing a day costs nothing.\n\n'
          'Want to think out loud? Talk to Sol.',
    );
  }
}

/// The three ways to check in, and the promise that the camera and microphone are never required.
class _WaysToCheckInPage extends StatelessWidget {
  const _WaysToCheckInPage({required this.media, required this.onChanged});
  final bool media;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return _OnboardingPage(
      illustration: const _ModeChoices(),
      title: 'How would you like to journal?',
      body: 'You can change this later. This choice doesn’t grant access.',
      extra: Column(
        children: [
          for (final option in [false, true])
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Material(
                color: colors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                  side: BorderSide(
                    color: media == option ? colors.bannerInk : colors.border,
                    width: media == option ? 2 : 1,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Semantics(
                  checked: media == option,
                  inMutuallyExclusiveGroup: true,
                  child: ListTile(
                    onTap: () => onChanged(option),
                    leading: Icon(
                      media == option
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: colors.bannerInk,
                    ),
                    title: Text(
                      option ? 'Include voice and video' : 'Text only',
                      style: TextStyle(
                        color: colors.ink,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    subtitle: Text(
                      option
                          ? 'Microphone or camera access is requested when you use it.'
                          : 'Start with writing.',
                      style: TextStyle(color: colors.mutedInk),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// What Solace may read, asked once and kindly: same switches as Permissions & privacy.
class _ReadingPage extends StatelessWidget {
  const _ReadingPage({
    required this.consent,
    required this.phonePatterns,
    required this.showMedia,
  });

  final ConsentController? consent;
  final PhonePatternsController? phonePatterns;
  final bool showMedia;

  @override
  Widget build(BuildContext context) {
    final consent = this.consent;
    return _OnboardingPage(
      title: 'What may Solace notice?',
      body:
          'Every switch starts off. Change any time in Permissions & privacy.',
      extra: consent == null
          ? null
          : ReadingChoices(
              consent: consent,
              phonePatterns: phonePatterns,
              showMedia: showMedia,
            ),
    );
  }
}

class _ModelsPage extends StatelessWidget {
  const _ModelsPage();

  @override
  Widget build(BuildContext context) => _OnboardingPage(
    title: 'Journal anywhere, even offline.',
    body:
        'Choose Whisper for voice and video transcripts. The research pack adds emotion estimates and requires approved access. Skip both to write text.',
    extra: const EdgeSetting(),
  );
}

class _ReminderPage extends StatelessWidget {
  const _ReminderPage({required this.controller});

  final ProfileController controller;

  @override
  Widget build(BuildContext context) {
    return _OnboardingPage(
      illustration: const _NotificationPreview(),
      title: 'Want a daily reminder?',
      body: 'Answer it from the notification or home-screen widget.',
      extra: ReminderChoice(controller: controller),
    );
  }
}

class _SleepPage extends StatelessWidget {
  const _SleepPage({required this.controller});

  final ProfileController controller;

  @override
  Widget build(BuildContext context) {
    return _OnboardingPage(
      title: 'When do you usually sleep?',
      body:
          'Suggestions then fit your night: shorter, gentler ideas late on. '
          'Stays on this phone. Skipping is fine.',
      extra: _NightStrip(controller: controller),
    );
  }
}

/// An optional name, to say hello, and the country that decides which emergency number and support lines are shown.
class _AboutPage extends StatelessWidget {
  const _AboutPage({
    required this.controller,
    required this.field,
    required this.onDone,
  });

  final ProfileController controller;
  final TextEditingController field;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: const BorderSide(color: Color(0xFFEBDCC0)),
    );
    return _OnboardingPage(
      title: 'What should Sol call you?',
      body:
          'Name and country are optional. Connected sessions can use your country for local resources. '
          'You can change it later.',
      extra: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final path = controller.profile.avatarPath;
              final image = path != null && File(path).existsSync()
                  ? FileImage(File(path))
                  : null;
              return Row(
                children: [
                  CircleAvatar(
                    radius: 26,
                    foregroundImage: image,
                    onForegroundImageError: image == null ? null : (_, _) {},
                    child: const Icon(Icons.person_outline_rounded),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () async {
                      try {
                        final picked = await ImagePicker().pickImage(
                          source: ImageSource.gallery,
                          maxWidth: 512,
                          maxHeight: 512,
                          imageQuality: 85,
                        );
                        if (picked == null) return;
                        final path = await copyProfilePhoto(File(picked.path));
                        await controller.saveIdentity(avatarPath: path);
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'Could not save that photo. You can add one later.',
                              ),
                            ),
                          );
                        }
                      }
                    },
                    child: const Text('Add a photo (optional)'),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('onboarding-name'),
            controller: field,
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.done,
            maxLength: 24,
            onSubmitted: (_) => onDone(),
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
            decoration: InputDecoration(
              hintText: 'Your name or a nickname',
              counterText: '',
              filled: true,
              fillColor: Colors.white,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 15,
              ),
              border: border,
              enabledBorder: border,
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(16),
                borderSide: const BorderSide(
                  color: AppColors.amber,
                  width: 1.8,
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          CountryPicker(controller: controller),
        ],
      ),
    );
  }
}

/// The last page: offline-first guarantee, server/account scope, and clinical boundary.
class _BeforeYouStartPage extends StatelessWidget {
  const _BeforeYouStartPage({required this.profile});
  final ProfileController profile;

  @override
  Widget build(BuildContext context) {
    return _OnboardingPage(
      title: 'Before you start',
      body:
          'Start on this phone. You can add chat and calls now or later in Chat > Connection.',
      extra: Column(
        children: [
          const _Note(
            icon: Icons.phone_android_rounded,
            color: Color(0xFF4F8A52),
            title: 'Encrypted on this phone',
            text:
                'Text journals work without a server or model. Readings require the research pack and your permission.',
          ),
          const SizedBox(height: 20),
          _ServerChoice(profile: profile),
          const SizedBox(height: 20),
          const _Note(
            icon: Icons.favorite_border_rounded,
            color: AppColors.coral,
            title: 'Reflection, not medical care',
            text:
                'Mood readings are estimates. Emergency contacts and help lines are in You > Support.',
          ),
        ],
      ),
    );
  }
}

class _ServerChoice extends StatefulWidget {
  const _ServerChoice({required this.profile});
  final ProfileController profile;

  @override
  State<_ServerChoice> createState() => _ServerChoiceState();
}

class _ServerChoiceState extends State<_ServerChoice> {
  String? notice;
  bool busy = false;

  Future<void> _choose({required bool managed}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final Uri base;
      String? key;
      if (managed) {
        base = CompanionServerConfig.managedOrigin!;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => AccountPage(profile: widget.profile),
          ),
        );
        if (!mounted || AccountService.instance.identity == null) return;
      } else {
        final result = await Navigator.of(context).push<ParsedServerEndpoint>(
          MaterialPageRoute(builder: (_) => const PairingQrScannerPage()),
        );
        if (!mounted || result == null) return;
        base = companionHttpBase(result.host, result.port);
        key = result.pairingKey;
        if (base.scheme != 'https' || key == null || key.length < 32) {
          setState(
            () => notice =
                'Use the private QR from Pairing on your own server. A managed server needs its own app configuration.',
          );
          return;
        }
      }
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Use ${base.host}?'),
          content: const Text(
            'Only connect to a server you trust. It can receive recent messages, conversation summaries, live call audio and enabled context. You can change servers in Chat > Connection.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save server'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true) return;
      if (key != null) {
        await PairingKeyStore.instance.saveKey(base, key);
      } else {
        await PairingKeyStore.instance.removeKey(base);
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(CompanionServerConfig.prefKeyPort, base.port);
      await prefs.setString(CompanionServerConfig.prefKeyHost, base.origin);
      if (mounted) {
        setState(() => notice = 'Saved ${base.host}. Open Chat to connect.');
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => notice =
              'Could not save this server. Try again later in Chat > Connection.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const _Note(
        icon: Icons.dns_outlined,
        color: Color(0xFF6E73C8),
        title: 'Your own server · Optional',
        text:
            'Open Pairing on your computer and scan its private QR code. No Solace account needed.',
      ),
      OutlinedButton.icon(
        key: const ValueKey('pair-own-server'),
        icon: const Icon(Icons.qr_code_scanner),
        onPressed: busy ? null : () => _choose(managed: false),
        label: const Text('Scan server QR'),
      ),
      if (CompanionServerConfig.managedOrigin != null)
        TextButton(
          key: const ValueKey('managed-server-sign-in'),
          onPressed: busy ? null : () => _choose(managed: true),
          child: Text(
            'Sign in for ${CompanionServerConfig.managedOrigin!.host}',
          ),
        ),
      if (notice != null) Text(notice!, textAlign: TextAlign.center),
    ],
  );
}

class _ModeChoices extends StatelessWidget {
  const _ModeChoices();

  @override
  Widget build(BuildContext context) {
    const modes = [
      (CheckInKind.text, 'Text'),
      (CheckInKind.voice, 'Voice'),
      (CheckInKind.video, 'Video'),
    ];
    return Row(
      children: [
        for (var index = 0; index < modes.length; index++) ...[
          if (index > 0) const SizedBox(width: 10),
          Expanded(
            child: Column(
              children: [
                AspectRatio(
                  aspectRatio: 1.35,
                  child: CheckInArt(kind: modes[index].$1, radius: 20),
                ),
                const SizedBox(height: 8),
                Text(
                  modes[index].$2,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
