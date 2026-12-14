import 'package:flutter/material.dart';

import '../../core/theme/typography.dart';
import '../../core/models/session_input.dart';
import '../../core/models/session_record.dart';
import '../../core/models/safety_assessment.dart';
import '../../core/widgets/page_back_button.dart';
import '../consent/emotion_consent_sheets.dart';
import '../journal/journal_ui.dart';
import '../../core/theme/solace_palette.dart';
import '../journal/journal_saved_page.dart';
import 'check_in_mode_page.dart';
import '../profile/profile_controller.dart';
import '../safety/safety_controller.dart';
import '../safety/support_resources_page.dart';
import '../sessions/session_controller.dart';

class TextCheckInPage extends StatefulWidget {
  const TextCheckInPage({
    required this.sessionController,
    required this.safetyController,
    this.profileController,
    super.key,
  });

  final SessionController sessionController;
  final SafetyController safetyController;
  final ProfileController? profileController;

  @override
  State<TextCheckInPage> createState() => _TextCheckInPageState();
}

class _TextCheckInPageState extends State<TextCheckInPage> {
  bool _showStarters = false;
  bool _confirming = false;
  bool _resting = false;
  final _focus = FocusNode();

  Future<bool> _allowExit({bool rest = false}) async {
    if (_confirming || _isSaving || _resting) return false;
    if (!_canSave) return true;
    _confirming = true;
    final discard = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Discard this entry?',
                style: Theme.of(sheet).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              const Text('Your words haven’t been saved.'),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: () => Navigator.pop(sheet, false),
                child: const Text('Keep writing'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(sheet, true),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(sheet).colorScheme.error,
                ),
                child: Text(rest ? 'Discard and rest' : 'Discard entry'),
              ),
            ],
          ),
        ),
      ),
    );
    _confirming = false;
    return discard == true;
  }

  Future<void> _leave() async {
    if (await _allowExit() && mounted && Navigator.canPop(context)) {
      Navigator.pop(context);
    }
  }

  final _textController = TextEditingController();
  bool _privateJournal = false;
  bool _isSaving = false;
  // The exact text the person already read the support screen for. Only an
  // unchanged text skips that screen; every save is still screened.
  String? _acknowledgedSafetyText;

  @override
  void dispose() {
    _focus.dispose();
    _textController.dispose();
    super.dispose();
  }

  Future<void> _declareRest() async {
    final controller = widget.profileController;
    if (controller == null || !await _allowExit(rest: true) || !mounted) return;
    setState(() => _resting = true);
    try {
      await controller.declareRestDay(DateTime.now());
    } catch (_) {
      if (!mounted) return;
      setState(() => _resting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not record rest. Try again.')),
      );
      return;
    }
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (Navigator.canPop(context)) Navigator.pop(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Rest noted. That counts.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  bool get _canSave => _textController.text.trim().isNotEmpty;

  Future<void> _save() async {
    if (!_canSave || _isSaving || _resting || _confirming) return;
    setState(() => _isSaving = true);

    final SessionRecord? session;
    try {
      session = await _screenAndSave();
    } catch (_) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Could not confirm the save. Your words are still here.',
            ),
          ),
        );
      return;
    }
    final saved = session;
    if (saved == null) return;
    if (!mounted) return;
    final controller = widget.sessionController;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) =>
            JournalSavedPage(session: saved, sessionController: controller),
      ),
    );
  }

  Future<SessionRecord?> _screenAndSave() async {
    final text = _textController.text.trim().isEmpty
        ? null
        : _textController.text.trim();
    if (text != null) {
      final assessment = await widget.safetyController.assessText(
        source: 'text_check_in',
        text: text,
      );
      if (assessment.level != SafetyLevel.clear &&
          text != _acknowledgedSafetyText) {
        if (mounted) {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => SupportResourcesPage(
                safetyController: widget.safetyController,
                profileController: widget.profileController,
                assessment: assessment,
              ),
            ),
          );
          if (mounted) {
            setState(() {
              _isSaving = false;
              _acknowledgedSafetyText = text;
            });
          }
        }
        return null;
      }
    }

    // The words are read for emotion on this phone only with the person's yes (asked once).
    final consent = CheckInModePage.consent;
    if (!_privateJournal && text != null && consent != null && mounted) {
      await askEmotionConsent(context, consent);
    }

    if (!mounted) return null;
    return widget.sessionController.saveSession(
      isPrivate: _privateJournal,
      mode: CaptureMode.text,
      text: text,
    );
  }

  /// Begins (or continues) the entry with a sentence starter, which is often the hardest part.
  void _begin(String starter) {
    if (_isSaving || _resting) return;
    _focus.requestFocus();
    final current = _textController.text;
    final spaced =
        current.isEmpty || current.endsWith(' ') || current.endsWith('\n')
        ? current
        : '$current ';
    final text = '$spaced$starter ';
    setState(() {
      _textController.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final busy = _isSaving || _resting;
    return PopScope(
      canPop: !_canSave && !busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _canSave && !busy) _leave();
      },
      child: Scaffold(
        backgroundColor: colors.background,
        body: JournalBackdrop(
          tint: JournalTint.text,
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                      child: Row(
                        children: [
                          PageBackButton(onPressed: _leave),
                          Expanded(
                            child: Text(
                              'Text check-in',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: colors.ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(22, 18, 22, 12),
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              'What’s on your mind?',
                              style: TextStyle(
                                fontFamily: solaceDisplayFamily,
                                fontSize: 23,
                                fontWeight: FontWeight.w600,
                                color: colors.ink,
                              ),
                            ),
                          ),
                          PrivateJournalSwitch(
                            value: _privateJournal,
                            onChanged: busy
                                ? null
                                : (v) {
                                    if (!_isSaving && !_resting) {
                                      setState(() => _privateJournal = v);
                                    }
                                  },
                          ),
                          const SizedBox(height: 6),
                          TextField(
                            controller: _textController,
                            focusNode: _focus,
                            readOnly: busy,
                            enableIMEPersonalizedLearning: false,
                            onChanged: (_) => setState(() {}),
                            minLines: 7,
                            maxLines: 14,
                            textCapitalization: TextCapitalization.sentences,
                            style: TextStyle(
                              fontSize: 16,
                              height: 1.5,
                              color: colors.ink,
                            ),
                            decoration: InputDecoration(
                              hintText: 'Let the thought land here…',
                              hintStyle: TextStyle(color: colors.mutedInk),
                              filled: true,
                              fillColor: colors.surface,
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(22),
                                borderSide: BorderSide(color: colors.border),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(22),
                                borderSide: BorderSide(
                                  color: colors.bannerInk,
                                  width: 1.5,
                                ),
                              ),
                              contentPadding: const EdgeInsets.all(18),
                            ),
                          ),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              TextButton.icon(
                                key: const ValueKey('journal-starters'),
                                onPressed: busy
                                    ? null
                                    : () => setState(
                                        () => _showStarters = !_showStarters,
                                      ),
                                icon: Icon(
                                  _showStarters ? Icons.remove : Icons.add,
                                  size: 18,
                                ),
                                label: Text(
                                  _showStarters
                                      ? 'Hide starters'
                                      : 'Add a starter',
                                ),
                              ),
                              if (_canSave)
                                Text(
                                  _isSaving ? 'Saving…' : 'Unsaved',
                                  style: TextStyle(color: colors.mutedInk),
                                ),
                            ],
                          ),
                          if (_showStarters)
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final starter in sentenceStarters(
                                  DateTime.now().hour,
                                ))
                                  _StarterChip(
                                    key: ValueKey('starter-$starter'),
                                    label: starter,
                                    onTap: () => _begin(starter),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 6, 22, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: _canSave && !busy
                                  ? LinearGradient(
                                      colors: [colors.amber, colors.coral],
                                    )
                                  : null,
                              borderRadius: BorderRadius.circular(18),
                            ),
                            child: FilledButton.icon(
                              key: const ValueKey('text-check-in-save'),
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.transparent,
                                foregroundColor: journalInk,
                                minimumSize: const Size(0, 52),
                              ),
                              onPressed: _canSave && !busy ? _save : null,
                              icon: _isSaving
                                  ? const SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.check_rounded),
                              label: const Text('Keep this moment'),
                            ),
                          ),
                          if (widget.profileController != null &&
                              MediaQuery.viewInsetsOf(context).bottom == 0)
                            TextButton(
                              key: const ValueKey('rest-today-checkin'),
                              onPressed: busy ? null : _declareRest,
                              child: const Text('Rest today instead'),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A sentence starter, tapped to begin the entry.
class _StarterChip extends StatelessWidget {
  const _StarterChip({required this.label, required this.onTap, super.key});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SolaceColors.from(context).surface,
      shape: const StadiumBorder(side: BorderSide(color: Color(0x55FFB534))),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: SolaceColors.from(context).ink,
            ),
          ),
        ),
      ),
    );
  }
}
