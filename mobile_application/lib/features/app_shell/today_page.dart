import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/widgets/scroll_edge.dart';
import 'today_footer.dart';

import '../../core/theme/solace_palette.dart';
import '../../domain/home/home_card_priority.dart';
import '../chat/chat_controller.dart';
import '../chat/conversation_history.dart';
import '../companion/companion_blob.dart';
import '../forest/forest_card_scene.dart';
import 'check_in_task_card.dart';

bool get _isTestEnvironment {
  try {
    return !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');
  } catch (_) {
    return false;
  }
}

class TodayPage extends StatelessWidget {
  const TodayPage({
    this.primaryCard = HomeCardType.checkIn,
    this.showSuggestion = false,
    this.suggestionCard,
    this.taskOffer,
    this.active = true,
    this.weekDots,
    this.hasPrivateToday = false,
    this.onOpenRhythm,
    this.homeRail,
    this.patternPrompt,
    this.dayRhythm,
    this.momentPrompt,
    this.footer,
    this.onTaskOpen,
    this.onTaskAccept,
    this.onTaskDecline,
    this.onBlobTap,
    this.setupCard,
    this.onContinueSetup,
    this.setupProgressBadge,
    this.currentTime,
    this.name,
    this.chatController,
    this.ambientAudioEnabled = true,
    this.rhythmCard,
    this.welcomeBackNotice,
    this.recapCard,
    this.forestCard,
    this.onStartCheckIn,
    this.onOpenSupport,
    this.onOpenChat,
    this.onStartNewChat,
    this.onOpenCall,
    super.key,
  });

  final HomeCardType primaryCard;

  /// Whether the standing suggestion card should appear below the primary one.
  final bool showSuggestion;

  /// The suggestion card itself, built by the shell so it can peek at the
  /// engine without the page needing to know about suggestions at all.
  final Widget? suggestionCard;

  /// The standing setup-progress card, or null once setup is done.
  final Widget? setupCard;

  /// The tiny setup meter under the date chip, or null once setup is done.
  final Widget? setupProgressBadge;

  /// Opens the baseline reflection quiz.
  final VoidCallback? onContinueSetup;

  /// The last seven days, under the greeting. Null if there is nothing to show.
  final Widget? weekDots;
  final bool hasPrivateToday;
  final VoidCallback? onOpenRhythm;

  /// Journal and the most recent conversation, side by side.
  final Widget? homeRail;

  /// A quiet question under the rail, such as asking whether anything is going on
  /// when the person's patterns have shifted. Null, or an empty box, when there
  /// is nothing to ask.
  final Widget? patternPrompt;

  /// Yesterday as a 24-hour ring, straight under the conversation rail.
  final Widget? dayRhythm;

  /// "Want me to remember this?", when a good moment is waiting for an answer.
  final Widget? momentPrompt;

  /// One quiet card and the sky, filling the space under everything else.
  final Widget? footer;
  final VoidCallback? onTaskOpen;

  /// The day's task, offered inside the check-in card rather than as a second
  /// card below it. Null once it has been declined or nothing is due.
  final TaskOffer? taskOffer;
  final bool active;
  final AsyncCallback? onTaskAccept;
  final AsyncCallback? onTaskDecline;

  /// Opens a brand-new conversation. Holding the shape now fills it with air and
  /// eventually pops it, so there is no separate long-press action here any more.
  final VoidCallback? onBlobTap;

  final DateTime? currentTime;

  /// What to call the person, if they said. Shown after the greeting.
  final String? name;
  final ChatController? chatController;

  /// Whether the user has allowed ambient audio in Settings.
  final bool ambientAudioEnabled;

  /// Optional rhythm summary, shown under the primary card so it stays
  /// subordinate to the one primary action.
  final Widget? rhythmCard;

  /// Optional one-off line for someone returning after a long gap.
  final Widget? welcomeBackNotice;

  /// "Your week is ready", for the first few days after a week ends.
  final Widget? recapCard;

  /// The growing tree inside the check-in card; null shows the original card.
  final ForestCardData? forestCard;

  final VoidCallback? onStartCheckIn;
  final VoidCallback? onOpenSupport;
  final VoidCallback? onOpenChat;
  final VoidCallback? onStartNewChat;
  final VoidCallback? onOpenCall;

  static String greetingForHour(int hour) {
    if (hour < 5) return 'Still awake';
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    final now = currentTime ?? DateTime.now();
    final given = name?.trim().split(RegExp(r'\s+')).first;
    final greeting = given == null || given.isEmpty
        ? greetingForHour(now.hour)
        : '${greetingForHour(now.hour)}, $given';
    final date = MaterialLocalizations.of(context).formatMediumDate(now);
    final card = _PrimaryCardContent.fromType(primaryCard);

    final colors = SolaceColors.from(context);
    return Container(
      decoration: BoxDecoration(
        color: colors.background,
        gradient: RadialGradient(
          center: const Alignment(0.88, -0.6),
          radius: 1.3,
          colors: [
            const Color(0x4DFFD07A),
            const Color(0x1AFF7F50),
            colors.background,
          ],
          stops: const [0.0, 0.45, 1.0],
        ),
      ),
      child: Stack(
        children: [
          // The sky is part of the page: anchored to the bottom of the screen,
          // fading upward into the background, with the content scrolling over it.
          if (footer != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SkyBackdrop(hour: now.hour + now.minute / 60),
            ),
          SafeArea(
            // No horizontal padding here: several sections below are deliberately
            // full-bleed, and a single padded column is what made the page read as
            // one stack of identical slabs.
            child: ScrollEdge(
              edge: (offset, _) => IgnorePointer(
                  key: const ValueKey('today-scroll-fade'),
                child: SizedBox(
                  height: 26,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter, end: Alignment.bottomCenter,
                        colors: [
                          colors.background.withValues(alpha: (offset / 26).clamp(0.0, 1.0)),
                          colors.background.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              list: (controller) => ListView(
                controller: controller,
                // Room for the floating pill, which overlays the page rather than
                // occupying a reserved strip.
                padding: const EdgeInsets.only(bottom: 120),
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(22, 20, 22, 0),
                    child: _buildMasthead(context, greeting, date),
                  ),
                  // The week sits directly under the greeting, with no label of its
                  // own: the marks say enough, and the row taps through to rest.
                  // The setup meter shares the week's row, so the greeting lines up with
                  // the date and the week lines up with the meter, whether or not the
                  // meter is there.
                  if (weekDots != null || setupProgressBadge != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 6, 22, 0),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          if (weekDots != null) weekDots!,
                          const Spacer(),
                          if (setupProgressBadge != null) setupProgressBadge!,
                        ],
                      ),
                    ),
                  // No divider and no gap here. The shape rises into the greeting, and
                  // a rule with empty space either side just pushed the one thing worth
                  // looking at further down the page.
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (welcomeBackNotice != null) welcomeBackNotice!,
                        if (recapCard != null) recapCard!,
                        // Support resources keep their own card: when someone has
                        // raised a safety flag, a companion shape is not what they
                        // need on screen.
                        if (primaryCard == HomeCardType.support)
                          _buildPrimaryCard(card)
                        else
                          _buildCompanionAnchor(context, card),
                      ],
                    ),
                  ),
                  // The "last four weeks" strip and the "talk it through" card used to
                  // live here. Both are gone: the week is now the marks under the
                  // greeting, and the companion is the shape above the card, so both
                  // were saying the same thing a second time.
                  const SizedBox(height: 26),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    child: homeRail ?? _buildSolCompanionHub(context),
                  ),
                  if (dayRhythm != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 14, 22, 0),
                      child: dayRhythm!,
                    ),
                  if (patternPrompt != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 22),
                      child: patternPrompt!,
                    ),
                  if (momentPrompt != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 22),
                      child: momentPrompt!,
                    ),
                  SizedBox(height: footer == null ? 26 : 0),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (setupCard != null) ...[
                          const SizedBox(height: 22),
                          setupCard!,
                        ],
                      ],
                    ),
                  ),
                  if (footer != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(22, 14, 22, 0),
                      child: footer!,
                    ),
                  const SizedBox(height: 30),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The greeting and the date, with no container around them.
  ///
  /// The greeting used to be the largest type on the screen at roughly 33px,
  /// which told the user that the most important fact available was that it was
  /// evening. It is orientation, so it is now set at a size that says so, with
  /// the date as a chip on the same baseline.
  Widget _buildMasthead(BuildContext context, String greeting, String date) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Text(
            greeting,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
              color: Color(0xFF4A3728),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: const Color(0xFF4A3728).withValues(alpha: 0.14),
            ),
          ),
          child: Text(
            date,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF7B6A55),
            ),
          ),
        ),
      ],
    );
  }

  /// What the top card's button does.
  ///
  /// Every card used to run the check-in flow regardless of what it said, so
  /// "Continue setup" opened a check-in and the support card did too. Each card
  /// now does what its own label promises.
  VoidCallback? _primaryAction(HomeCardType type) {
    return switch (type) {
      HomeCardType.support => onOpenSupport,
      HomeCardType.checkIn => onStartCheckIn,
      HomeCardType.onboarding => onContinueSetup,
      // After today's first entry the card invites another one: the same text / voice / video choice,
      // and the new entry is added to today's journal.
      HomeCardType.defaultAction => onStartCheckIn,
    };
  }

  /// The resting diameter of the shape on Home.
  ///
  /// Exposed only so the measurement test can check the rendered result against
  /// the intent. Nothing outside this file should position the blob by it.
  @visibleForTesting
  static const double blobDiameterOnHome = 118;

  static const double _blobDiameter = blobDiameterOnHome;

  /// How the card is inset below the shape.
  static const double _cardInset = 40;

  /// Where the blob's layout box goes, so the *shape* lands where it should.
  ///
  /// Derived from the overlap rather than written as a bare number, because the
  /// box is nearly twice the shape's diameter and a hardcoded offset silently
  /// stops meaning what it says. Two earlier attempts to tune this by hand moved
  /// it the wrong way, so the arithmetic is now the whole of the behaviour.
  ///
  /// The box's top plus half the box is the shape's centre; the shape's bottom
  /// then has to land [_overlapFraction] of a diameter below the card's top
  /// edge. Solving for the box's top gives the expression below.
  ///
  /// Raising the shape means *lowering* [_overlapFraction]. That inversion is
  /// exactly why this was wrong twice by hand.
  static double get _shapeTop =>
      _blobDiameter * _overlapFraction +
      _cardInset -
      CompanionBlob.boxExtentFor(_blobDiameter) / 2 -
      _blobDiameter / 2;

  /// Fraction of the shape's diameter that hangs *below* the card's top edge.
  ///
  /// This is the design decision and the only number that should be changed to
  /// move the shape. It measured around 0.51, which put the bubble sitting half
  /// on the card and half off it. It wants to be nearer a third, so the shape
  /// hangs mostly above the card and only breaks its top edge.
  @visibleForTesting
  static const double blobOverlapFraction = 0.32;

  static const double _overlapFraction = blobOverlapFraction;

  /// The companion shape, with the check-in card tucked underneath it.
  ///
  /// The blob breaks the card's silhouette rather than sitting above it on a
  /// separate plane, which is what makes the two read as one object and gives
  /// the page an anchor instead of another card in a column.
  Widget _buildCompanionAnchor(BuildContext context, _PrimaryCardContent card) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Sits below the shape by [_cardInset], which combined with
        // [_overlapFraction] is what puts the card's top edge across the shape's
        // lower third. Measured, not guessed: the layout box is much larger than
        // the shape, so the offset that positions one says nothing about where
        // the other appears.
        Padding(
          padding: const EdgeInsets.only(top: _cardInset),
          child: CheckInTaskCard(
            eyebrow: card.eyebrow,
            headline: card.title,
            subtitle: hasPrivateToday && primaryCard == HomeCardType.defaultAction
                ? 'Private journal saved today. Add another entry.'
                : card.subtitle,
            ctaLabel: card.action,
            onCta: _primaryAction(primaryCard),
            forest: forestCard,
            journalFollowUp: primaryCard == HomeCardType.defaultAction,
            task: taskOffer,
            active: active,
            onTaskAccept: onTaskAccept,
            onTaskOpen: onTaskOpen,
            onTaskDecline: onTaskDecline,
          ),
        ),
        Positioned(
          // Lifts the box so the *shape's* crown lands level with the greeting,
          // which is where it was before. Anchoring the box rather than the shape
          // would drop the visible crown by the difference between the two, and
          // that difference is now large: the box is several times the resting
          // shape's width so that the swell and the glow have somewhere to go.
          top: _shapeTop,
          left: 0,
          right: 0,
          child: Center(
            child: CompanionBlob(
              // The resting shape. Smaller than the 146 the solid version used,
              // because this one is translucent and carries its own glow: at the
              // old size it outweighed the check-in card it is meant to point at.
              diameter: _blobDiameter,
              onTap: onBlobTap,
              palette: switch (forestCard?.palette.name) {
                'night' => CompanionBlobPalette.night,
                'dusk' => CompanionBlobPalette.dusk,
                _ => CompanionBlobPalette.warm,
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPrimaryCard(_PrimaryCardContent card) {
    return Container(
      decoration: BoxDecoration(
        // 24 rather than 32: the corner geometry now says something, since the
        // companion card and the idea card use different radii.
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: const Alignment(-0.6, -1.0),
          end: const Alignment(0.8, 1.0),
          colors: card.gradientColors,
        ),
        // A soft lift, not the hard offset band that used to sit under every
        // card and read as a second slab peeking out from behind.
        boxShadow: [
          BoxShadow(
            color: card.shadowColor.withValues(alpha: 0.30),
            blurRadius: 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: Stack(
          children: [
            const Positioned.fill(child: _AnimatedSpinningSun()),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 26, 24, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 5,
                        height: 5,
                        decoration: BoxDecoration(
                          color: card.foregroundColor.withValues(alpha: 0.45),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        card.eyebrow,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.8,
                          // Full strength, not 0.7: the eyebrow was sitting at
                          // roughly 1.8:1 against this card's own fill.
                          color: card.foregroundColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    card.title,
                    style: TextStyle(
                      fontSize: 26,
                      height: 1.15,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                      color: card.foregroundColor,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    card.subtitle,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.45,
                      fontWeight: FontWeight.w600,
                      color: card.foregroundColor.withValues(alpha: 0.90),
                    ),
                  ),
                  const SizedBox(height: 24),
                  GestureDetector(
                    onTap: _primaryAction(primaryCard),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(20, 9, 10, 9),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0xFFFFFEF7), Color(0xFFFFF6DE)],
                        ),
                        borderRadius: BorderRadius.circular(999),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x3B78460A),
                            blurRadius: 18,
                            offset: Offset(0, 8),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            card.action,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w800,
                              color: card.ctaTextColor,
                              letterSpacing: 0.1,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Container(
                            width: 30,
                            height: 30,
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [Color(0xFFFFC24F), Color(0xFFFF9F45)],
                              ),
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: Color(0x40A05A0A),
                                  blurRadius: 8,
                                  offset: Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Icon(
                              card.icon,
                              size: 16,
                              color: const Color(0xFFFFFDF3),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openChatFromPrompt() {
    final active = chatController?.activeConversation;
    if (active != null && active.messages.any((m) => m.isUser)) {
      onStartNewChat?.call();
    } else {
      onOpenChat?.call();
    }
  }

  void _openHistorySheet(BuildContext context) {
    ConversationHistorySheet.show(
      context,
      chatController: chatController,
      activeThreadId: null,
      onSelectThread: (thread) {
        chatController?.switchConversation(thread.id);
        onOpenChat?.call();
      },
      onNewConversation: () {
        chatController?.startNewConversation();
        onOpenChat?.call();
      },
      onDeleteThread: (id) {
        chatController?.deleteConversation(id);
      },
    );
  }

  Widget _buildSolCompanionHub(BuildContext context) {
    if (chatController != null) {
      return AnimatedBuilder(
        animation: chatController!,
        builder: (context, _) => _buildCompanionCard(context),
      );
    }
    return _buildCompanionCard(context);
  }

  Widget _buildCompanionCard(BuildContext context) {
    final now = currentTime ?? DateTime.now();
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final convs = chatController?.conversations ?? const [];
    final hasHistory = convs.isNotEmpty;
    final activeConv =
        chatController?.activeConversation != null &&
            chatController!.activeConversation!.isPersistent
        ? chatController!.activeConversation!
        : (hasHistory ? convs.first : null);
    final excerpt = activeConv?.preview;
    final meta = activeConv != null ? '${activeConv.dateStr} · Recent' : null;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xF5FFFDF8),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0x38FFB534), width: 1.0),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0C784614),
            blurRadius: 18,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: () {
              if (activeConv != null) {
                chatController?.switchConversation(activeConv.id);
                onOpenChat?.call();
              } else {
                _openChatFromPrompt();
              }
            },
            child: Stack(
              children: [
                const Positioned(
                  left: -30,
                  top: -40,
                  width: 140,
                  height: 140,
                  child: _BreathingGlow(),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Header Row: Eyebrow + dynamic trailing info
                      Row(
                        children: [
                          const _Eyebrow('SOL · COMPANION'),
                          const Spacer(),
                          if (hasHistory)
                            InkWell(
                              onTap: () => _openHistorySheet(context),
                              borderRadius: BorderRadius.circular(8),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.history_rounded,
                                      size: 13,
                                      color: Color(0xFFB08A5E),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '${convs.length} ${convs.length == 1 ? 'reflection' : 'reflections'}',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.2,
                                        color: Color(0xFFB08A5E),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          else
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const _LivingAudioWaveform(),
                                const SizedBox(width: 6),
                                Text(
                                  timeStr,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFFA5937C),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      // Core Interactive Row: Living Orb + Content + Primary Action
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          const _LivingCompanionOrb(),
                          const SizedBox(width: 12),
                          Expanded(
                            child: hasHistory && excerpt != null
                                ? Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Text(
                                        'Talk it through',
                                        style: TextStyle(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.2,
                                          color: Color(0xFF3E2818),
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '“$excerpt”',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          fontStyle: FontStyle.italic,
                                          color: Color(0xFF6B533E),
                                        ),
                                      ),
                                      if (meta != null) ...[
                                        const SizedBox(height: 2),
                                        Text(
                                          meta,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: Color(0xFFA5937C),
                                          ),
                                        ),
                                      ],
                                    ],
                                  )
                                : const Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        'Talk it through',
                                        style: TextStyle(
                                          fontSize: 15.5,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.2,
                                          color: Color(0xFF3E2818),
                                        ),
                                      ),
                                      SizedBox(height: 2),
                                      Text(
                                        'A private space to talk or write what is on your mind.',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          height: 1.3,
                                          fontWeight: FontWeight.w500,
                                          color: Color(0xFF7B6A55),
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                          const SizedBox(width: 10),
                          // Tactical Action Button
                          if (hasHistory)
                            _SolPillButton(
                              label: 'Resume',
                              icon: Icons.arrow_forward_rounded,
                              isPrimary: true,
                              onTap: () {
                                if (activeConv != null) {
                                  chatController?.switchConversation(
                                    activeConv.id,
                                  );
                                }
                                onOpenChat?.call();
                              },
                            )
                          else
                            _SolPillButton(
                              label: 'Open chat',
                              icon: Icons.arrow_forward_rounded,
                              isPrimary: true,
                              onTap: _openChatFromPrompt,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // The footer is gone: the page no longer ends with reassurance copy.
}

class _AnimatedSpinningSun extends StatefulWidget {
  const _AnimatedSpinningSun();

  @override
  State<_AnimatedSpinningSun> createState() => _AnimatedSpinningSunState();
}

class _AnimatedSpinningSunState extends State<_AnimatedSpinningSun>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 28),
    );
    if (!_isTestEnvironment) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return CustomPaint(
          painter: _CardPetalPainter(
            rotationAngle: _controller.value * 2 * math.pi,
          ),
        );
      },
    );
  }
}

class _CardPetalPainter extends CustomPainter {
  const _CardPetalPainter({this.rotationAngle = 0.0});

  final double rotationAngle;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width - 24, 24);
    final paintFill = Paint()
      ..color = const Color(0x40FFFDF0)
      ..style = PaintingStyle.fill;
    final paintStroke = Paint()
      ..color = const Color(0x55FFFDF0)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3;

    canvas.drawCircle(center, 78, paintStroke);
    canvas.drawCircle(center, 58, paintStroke);
    canvas.drawCircle(center, 40, paintFill);
    canvas.drawCircle(center, 26, paintFill);

    for (var i = 0; i < 8; i++) {
      final angle = (i * 45) * 3.141592653589793 / 180 + rotationAngle;
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(angle);
      final petalRect = Rect.fromCenter(
        center: const Offset(0, -66),
        width: 22,
        height: 48,
      );
      canvas.drawOval(petalRect, paintFill);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _CardPetalPainter oldDelegate) =>
      oldDelegate.rotationAngle != rotationAngle;
}

class _BreathingGlow extends StatefulWidget {
  const _BreathingGlow();

  @override
  State<_BreathingGlow> createState() => _BreathingGlowState();
}

class _BreathingGlowState extends State<_BreathingGlow>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3200),
    );
    if (!_isTestEnvironment) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // ponytail: reduced-motion check needs an inherited lookup, so it lives here
    if (!_isTestEnvironment && MediaQuery.disableAnimationsOf(context)) {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_c.isAnimating) {
      return _glow(0.75, 1.0);
    }
    return AnimatedBuilder(
      animation: _c,
      builder: (context, _) => _glow(
        0.55 + 0.40 * Curves.easeInOutSine.transform(_c.value),
        0.96 + 0.10 * _c.value,
      ),
    );
  }

  Widget _glow(double opacity, double scale) => Opacity(
    opacity: opacity,
    child: Transform.scale(
      scale: scale,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: const [Color(0x57FFB534), Color(0x00FFB534)],
          ),
        ),
        child: const SizedBox.expand(),
      ),
    ),
  );
}

class _LivingAudioWaveform extends StatefulWidget {
  const _LivingAudioWaveform();

  @override
  State<_LivingAudioWaveform> createState() => _LivingAudioWaveformState();
}

class _LivingAudioWaveformState extends State<_LivingAudioWaveform>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
    if (!_isTestEnvironment) {
      _controller.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_isTestEnvironment && MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_controller.isAnimating) {
      return _buildStaticWave();
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value * 2 * math.pi;
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _bar(5.0 + 4.0 * math.sin(t)),
            const SizedBox(width: 2.5),
            _bar(7.0 + 7.0 * math.sin(t + 1.2)),
            const SizedBox(width: 2.5),
            _bar(6.0 + 6.0 * math.sin(t + 2.4)),
            const SizedBox(width: 2.5),
            _bar(4.0 + 4.0 * math.sin(t + 3.6)),
          ],
        );
      },
    );
  }

  Widget _buildStaticWave() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _bar(7.0),
        const SizedBox(width: 2.5),
        _bar(13.0),
        const SizedBox(width: 2.5),
        _bar(10.0),
        const SizedBox(width: 2.5),
        _bar(6.0),
      ],
    );
  }

  Widget _bar(double height) {
    return Container(
      width: 2.5,
      height: height.clamp(3.5, 16.0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(2),
        gradient: const LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xFFE86034), Color(0xFFFFB534)],
        ),
      ),
    );
  }
}

class _Eyebrow extends StatelessWidget {
  const _Eyebrow(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 4,
          height: 4,
          decoration: const BoxDecoration(
            color: Color(0xFFC2622F),
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.6,
            color: Color(0xFFC2622F),
          ),
        ),
      ],
    );
  }
}

class _TextCta extends StatefulWidget {
  const _TextCta(this.label, {required this.onTap});
  final String label;
  final VoidCallback? onTap;

  @override
  State<_TextCta> createState() => _TextCtaState();
}

class _TextCtaState extends State<_TextCta> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.2,
      color: Color(0xFFE86034),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.label, style: style),
            const SizedBox(width: 6),
            // typographic arrow, NOT Icon; nudges 4px right while pressed
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              transform: Matrix4.translationValues(_pressed ? 4 : 0, 0, 0),
              child: const Text('→', style: style),
            ),
          ],
        ),
      ),
    );
  }
}

class _PrimaryCardContent {
  const _PrimaryCardContent({
    required this.eyebrow,
    required this.title,
    required this.subtitle,
    required this.action,
    required this.icon,
    this.gradientColors = const [
      Color(0xFFFFD07A),
      Color(0xFFFFB534),
      Color(0xFFFFA446),
    ],
    this.shadowColor = const Color(0x55E28C1E),
    this.foregroundColor = const Color(0xFF55350F),
    this.ctaTextColor = const Color(0xFFB0680C),
  });

  final String eyebrow;
  final String title;
  final String subtitle;
  final String action;
  final IconData icon;
  final List<Color> gradientColors;
  final Color shadowColor;
  final Color foregroundColor;
  final Color ctaTextColor;

  factory _PrimaryCardContent.fromType(HomeCardType type) {
    return switch (type) {
      HomeCardType.support => const _PrimaryCardContent(
        eyebrow: 'SUPPORT AVAILABLE',
        title: 'Support is\nhere when needed',
        subtitle: 'You do not have to face the next moment alone.',
        action: 'View support',
        icon: Icons.favorite_rounded,
        gradientColors: [
          Color(0xFFFF9E7A),
          Color(0xFFFF7F50),
          Color(0xFFE86034),
        ],
        shadowColor: Color(0x55E86034),
        foregroundColor: Colors.white,
        ctaTextColor: Color(0xFFD64D20),
      ),
      HomeCardType.checkIn => const _PrimaryCardContent(
        eyebrow: 'DAILY CHECK-IN',
        title: 'How does your mind\nfeel right now?',
        subtitle: 'A calm 2-minute space to notice where you are.',
        action: 'Check in now',
        icon: Icons.arrow_forward_rounded,
      ),
      // Setup is a utility, so it is the least saturated card on the page
      // rather than the loudest. It used to be a saturated orange slab whose
      // white button out-shouted the companion, for the least valuable action
      // on the screen.
      HomeCardType.onboarding => const _PrimaryCardContent(
        eyebrow: 'GETTING STARTED',
        title: 'Make Solace\nfeel more like you',
        subtitle: 'A few choices shape what you see here.',
        action: 'Continue setup',
        icon: Icons.arrow_forward_rounded,
        gradientColors: [
          Color(0xFFFFF3DE),
          Color(0xFFFBE4C0),
          Color(0xFFF6D5A5),
        ],
        shadowColor: Color(0x33B0793A),
        foregroundColor: Color(0xFF4A3213),
        ctaTextColor: Color(0xFF8A5A16),
      ),
      HomeCardType.defaultAction => const _PrimaryCardContent(
        eyebrow: "TODAY'S JOURNAL",
        title: 'Got anything\nelse to say?',
        subtitle: 'Add another entry today: text, voice or video.',
        action: 'Add to today',
        icon: Icons.arrow_forward_rounded,
      ),
    };
  }
}

class _LivingCompanionOrb extends StatefulWidget {
  const _LivingCompanionOrb();

  @override
  State<_LivingCompanionOrb> createState() => _LivingCompanionOrbState();
}

class _LivingCompanionOrbState extends State<_LivingCompanionOrb>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 6200),
  );

  @override
  void initState() {
    super.initState();
    if (!_isTestEnvironment) {
      _ctrl.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_isTestEnvironment && MediaQuery.disableAnimationsOf(context)) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 42,
      height: 42,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _WaterBubblePainter(animation: _ctrl),
          child: Center(
            child: AnimatedBuilder(
              animation: _ctrl,
              builder: (context, _) {
                final tau = _ctrl.value * 2 * math.pi;
                return Transform.translate(
                  offset: Offset(0, math.sin(tau) * 0.8),
                  child: Icon(
                    Icons.bubble_chart_rounded,
                    size: 16,
                    color: Colors.white.withValues(alpha: 0.94),
                    shadows: [
                      Shadow(
                        color: const Color(0xFF9E3D0A).withValues(alpha: 0.40),
                        blurRadius: 3.5,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _WaterBubblePainter extends CustomPainter {
  _WaterBubblePainter({required this.animation}) : super(repaint: animation);

  final Animation<double> animation;

  static Path _buildClosedFluidSpline(List<Offset> points) {
    final path = Path();
    final count = points.length;
    if (count < 3) return path;

    final midPoints = List<Offset>.generate(count, (i) {
      final p0 = points[i];
      final p1 = points[(i + 1) % count];
      return Offset((p0.dx + p1.dx) / 2, (p0.dy + p1.dy) / 2);
    });

    path.moveTo(midPoints[count - 1].dx, midPoints[count - 1].dy);
    for (var i = 0; i < count; i++) {
      path.quadraticBezierTo(
        points[i].dx,
        points[i].dy,
        midPoints[i].dx,
        midPoints[i].dy,
      );
    }
    path.close();
    return path;
  }

  static Path _generateFluidBlob({
    required Offset center,
    required double radius,
    required double tau,
    required double rotation,
    required double amp1,
    required double amp2,
    required double amp3,
    double phase1 = 0.0,
    double phase2 = 1.1,
    double phase3 = 2.3,
    int freq1 = 1,
    int freq2 = -1,
    int freq3 = 2,
  }) {
    const numPoints = 36;
    final points = <Offset>[];

    for (var i = 0; i < numPoints; i++) {
      final theta = (i / numPoints) * 2 * math.pi;

      final harmR =
          1.0 +
          amp1 * math.sin(2 * theta + freq1 * tau + phase1) +
          amp2 * math.cos(3 * theta + freq2 * tau + phase2) +
          amp3 * math.sin(5 * theta + freq3 * tau + phase3);

      final r = radius * harmR;
      final rotTheta = theta + rotation;
      final x = center.dx + r * math.cos(rotTheta);
      final y = center.dy + r * math.sin(rotTheta);
      points.add(Offset(x, y));
    }

    return _buildClosedFluidSpline(points);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseRadius = size.width * 0.39; // ~16.4dp on 42x42
    final tau = animation.value * 2 * math.pi;

    // 1. Radiant Living Atmosphere Glow (breathing warm aura)
    final glowPulse = 0.28 + 0.12 * math.sin(tau);
    final glowRadius = baseRadius * 1.38;
    final glowPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          const Color(0xFFFFB534).withValues(alpha: glowPulse),
          const Color(0xFFFF7F50).withValues(alpha: glowPulse * 0.5),
          const Color(0xFFFF7F50).withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.52, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: glowRadius));
    canvas.drawCircle(center, glowRadius, glowPaint);

    // 2. Primary Fluid Water Bubble Body
    final outerPath = _generateFluidBlob(
      center: center,
      radius: baseRadius * (1.0 + 0.032 * math.sin(tau)),
      tau: tau,
      rotation: tau, // 1 complete slow clockwise rotation per 6.2s period
      amp1: 0.052,
      amp2: 0.036,
      amp3: 0.016,
    );

    // Orbiting gradient center creates rich fluid refraction
    final orbitX = 0.32 * math.cos(tau) - 0.12;
    final orbitY = 0.32 * math.sin(tau) - 0.18;
    final bodyPaint = Paint()
      ..shader =
          RadialGradient(
            center: Alignment(orbitX, orbitY),
            radius: 0.98,
            colors: const [
              Color(0xFFFFF1D6), // Sunlight reflection core
              Color(0xFFFFC248), // Golden honey body
              Color(0xFFFF8B3D), // Warm amber refraction
              Color(0xFFFF6238), // Soft coral water depth
            ],
            stops: [0.0, 0.36, 0.72, 1.0],
          ).createShader(
            Rect.fromCircle(center: center, radius: baseRadius * 1.15),
          );
    canvas.drawPath(outerPath, bodyPaint);

    // 3. Inner Counter-Swirling Liquid Depth
    final innerCenter = Offset(
      center.dx - baseRadius * 0.08 * math.cos(tau),
      center.dy - baseRadius * 0.08 * math.sin(tau),
    );
    final innerPath = _generateFluidBlob(
      center: innerCenter,
      radius: baseRadius * 0.66 * (1.0 + 0.04 * math.cos(tau)),
      tau: tau,
      rotation: -tau, // Counter-rotating for 3D liquid shear
      amp1: 0.060,
      amp2: 0.042,
      amp3: 0.018,
      freq1: -2,
      freq2: 1,
      freq3: -2,
      phase1: 0.8,
      phase2: 2.1,
      phase3: 1.4,
    );

    final innerPaint = Paint()
      ..shader =
          RadialGradient(
            center: const Alignment(-0.25, -0.25),
            radius: 0.88,
            colors: [
              Colors.white.withValues(alpha: 0.45),
              const Color(0xFFFFE6A8).withValues(alpha: 0.28),
              const Color(0xFFFF953E).withValues(alpha: 0.0),
            ],
            stops: const [0.0, 0.48, 1.0],
          ).createShader(
            Rect.fromCircle(center: innerCenter, radius: baseRadius * 0.72),
          );
    canvas.drawPath(innerPath, innerPaint);

    // 4. Floating Micro-Bubbles (effervescent liquid droplets inside)
    final mb1Center = Offset(
      center.dx + math.sin(tau) * (baseRadius * 0.28),
      center.dy + math.cos(tau) * (baseRadius * 0.20) - 1.8,
    );
    canvas.drawCircle(
      mb1Center,
      1.7,
      Paint()..color = Colors.white.withValues(alpha: 0.40),
    );
    canvas.drawCircle(
      Offset(mb1Center.dx - 0.4, mb1Center.dy - 0.4),
      0.6,
      Paint()..color = Colors.white.withValues(alpha: 0.90),
    );

    final mb2Center = Offset(
      center.dx - math.cos(tau) * (baseRadius * 0.24),
      center.dy + math.sin(tau) * (baseRadius * 0.22) + 2.2,
    );
    canvas.drawCircle(
      mb2Center,
      1.2,
      Paint()..color = Colors.white.withValues(alpha: 0.30),
    );
    canvas.drawCircle(
      Offset(mb2Center.dx - 0.3, mb2Center.dy - 0.3),
      0.4,
      Paint()..color = Colors.white.withValues(alpha: 0.85),
    );

    // 5. Specular Water Bubble Caustics & Sheen
    // Top-Left Primary Specular Arc Highlight
    final sheenCenter = Offset(
      center.dx - baseRadius * (0.32 + 0.025 * math.sin(tau)),
      center.dy - baseRadius * (0.36 + 0.025 * math.cos(tau)),
    );
    final sheenRadius = baseRadius * 0.40;
    final sheenPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          Colors.white.withValues(alpha: 0.88),
          Colors.white.withValues(alpha: 0.30),
          Colors.white.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.45, 1.0],
      ).createShader(Rect.fromCircle(center: sheenCenter, radius: sheenRadius));
    canvas.drawCircle(sheenCenter, sheenRadius, sheenPaint);

    // Secondary Pinpoint Glint (water shine)
    final glintCenter = Offset(
      center.dx - baseRadius * (0.50 + 0.015 * math.cos(tau)),
      center.dy - baseRadius * (0.12 + 0.015 * math.sin(tau)),
    );
    canvas.drawCircle(
      glintCenter,
      1.3,
      Paint()..color = Colors.white.withValues(alpha: 0.85),
    );

    // Bottom-Right Subsurface Caustic Bounce
    final bounceCenter = Offset(
      center.dx + baseRadius * (0.28 + 0.02 * math.cos(tau)),
      center.dy + baseRadius * (0.30 + 0.02 * math.sin(tau)),
    );
    final bounceRadius = baseRadius * 0.42;
    final bouncePaint = Paint()
      ..shader =
          RadialGradient(
            colors: [
              const Color(0xFFFFE8C2).withValues(alpha: 0.35),
              const Color(0xFFFFB534).withValues(alpha: 0.0),
            ],
            stops: const [0.0, 1.0],
          ).createShader(
            Rect.fromCircle(center: bounceCenter, radius: bounceRadius),
          );
    canvas.drawCircle(bounceCenter, bounceRadius, bouncePaint);

    // 6. Surface-Tension Shimmer Rim Stroke
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..shader =
          SweepGradient(
            startAngle: 0.0,
            endAngle: 2 * math.pi,
            transform: GradientRotation(tau - math.pi * 0.75),
            colors: [
              Colors.white.withValues(alpha: 0.88),
              Colors.white.withValues(alpha: 0.35),
              const Color(0xFFFFCA7A).withValues(alpha: 0.22),
              Colors.white.withValues(alpha: 0.88),
            ],
            stops: const [0.0, 0.38, 0.70, 1.0],
          ).createShader(
            Rect.fromCircle(center: center, radius: baseRadius * 1.15),
          );
    canvas.drawPath(outerPath, rimPaint);
  }

  @override
  bool shouldRepaint(covariant _WaterBubblePainter oldDelegate) {
    return oldDelegate.animation.value != animation.value;
  }
}

class _SolPillButton extends StatefulWidget {
  const _SolPillButton({
    required this.label,
    required this.icon,
    this.isPrimary = true,
    this.onTap,
  });

  final String label;
  final IconData icon;
  final bool isPrimary;
  final VoidCallback? onTap;

  @override
  State<_SolPillButton> createState() => _SolPillButtonState();
}

class _SolPillButtonState extends State<_SolPillButton> {
  var _hovered = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      onTapDown: (_) => setState(() => _hovered = true),
      onTapUp: (_) => setState(() => _hovered = false),
      onTapCancel: () => setState(() => _hovered = false),
      child: AnimatedScale(
        scale: _hovered ? 0.95 : 1.0,
        duration: const Duration(milliseconds: 120),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7.5),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFFFB534), Color(0xFFFF954E)],
            ),
            borderRadius: BorderRadius.circular(999),
            boxShadow: const [
              BoxShadow(
                color: Color(0x38FF8A3D),
                blurRadius: 8,
                offset: Offset(0, 3),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.label,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  // Dark ink, not white. White on this amber measures about
                  // 2:1, which fails at any size, and on a low-end panel in
                  // daylight it is unreadable. This is 6.8:1.
                  color: Color(0xFF3F2A0E),
                  letterSpacing: 0.1,
                ),
              ),
              const SizedBox(width: 4),
              Icon(widget.icon, size: 13, color: const Color(0xFF3F2A0E)),
            ],
          ),
        ),
      ),
    );
  }
}
