import 'package:flutter/material.dart';

import '../../core/models/consent.dart';
import '../../core/models/memory_moment.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../domain/chat/conversation_search.dart';
import '../chat/chat_controller.dart';
import '../chat/highlighted_text.dart';
import '../consent/consent_controller.dart';
import '../footprint/life_pulse_controller.dart';
import '../profile/profile_controller.dart';
import 'companion_memory_context.dart';
import 'moments_controller.dart';

const _ink = kitInk;
const _soft = Color(0xFF6C5E50);
const _muted = kitMuted;
const _line = kitLine;

const _months = [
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

/// Everything Sol remembers about the person and everything it is told, in one
/// place: what is shared and exactly how it reads, every moment with edit, set
/// aside and delete, and the switch for being asked at all.
class WhatSolRemembersPage extends StatefulWidget {
  const WhatSolRemembersPage({
    required this.moments,
    required this.memory,
    required this.consent,
    required this.profileController,
    this.chat,
    this.lifePulse,
    super.key,
  });

  final LifePulseController? lifePulse;

  /// With it, the notes Sol keeps on long conversations are listed here too.
  final ChatController? chat;
  final MomentsController moments;
  final CompanionMemoryContext memory;
  final ConsentController consent;
  final ProfileController profileController;

  @override
  State<WhatSolRemembersPage> createState() => _WhatSolRemembersPageState();
}

class _WhatSolRemembersPageState extends State<WhatSolRemembersPage> {
  final _searchController = TextEditingController();
  String _searchQuery = '';

  LifePulseController? get lifePulse => widget.lifePulse;
  ChatController? get chat => widget.chat;
  MomentsController get moments => widget.moments;
  CompanionMemoryContext get memory => widget.memory;
  ConsentController get consent => widget.consent;
  ProfileController get profileController => widget.profileController;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matchesText(List<String> fields) {
    final terms = searchQueryTerms(_searchQuery);
    if (terms.isEmpty) return true;
    final haystack = fields.join(' ').toLowerCase();
    return terms.every(haystack.contains);
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    return Scaffold(
      backgroundColor: colors.background,
      body: ListenableBuilder(
        listenable: Listenable.merge([
          moments,
          consent,
          profileController,
          ?chat,
          ?lifePulse,
          ?memory.userFacts,
        ]),
        builder: (context, _) => ListView(
          padding: EdgeInsets.zero,
          children: [
            const PageHero(
              scene: HeroScene.memory,
              title: 'What Sol remembers',
              subtitle: 'Nothing is kept or shared unless you say so.',
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _glance(),
                  const KitLabel('WHAT SOL IS TOLD'),
                  _snippetCard(context),
                  if (memory.userFacts != null) ...[
                    const SizedBox(height: 10),
                    _userFactsCard(context, memory.userFacts!),
                  ],
                  const SizedBox(height: 10),
                  _momentsToldCard(context),
                  const KitLabel('HOW YOU SOUND'),
                  _emotionCard(context),
                  const SizedBox(height: 10),
                  _faceCard(context),
                  const KitLabel('YOUR MOMENTS'),
                  if (moments.all.isNotEmpty ||
                      (chat?.conversations.any((c) => c.hasSummary) ??
                          false)) ...[
                    _searchBar(),
                    const SizedBox(height: 10),
                  ],
                  _momentList(context),
                  const SizedBox(height: 10),
                  _addButton(context),
                  if (chat != null) ..._notes(context),
                  const KitLabel('ASKING'),
                  _askingCard(),
                  ..._personalizationSection(context),
                  const SizedBox(height: 18),
                  if (moments.all.isNotEmpty)
                    Center(
                      child: TextButton(
                        key: const ValueKey('forget-all-moments'),
                        onPressed: () => _confirmForgetAll(context),
                        style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFFB5503C),
                        ),
                        child: const Text(
                          'Forget all my moments',
                          style: TextStyle(fontWeight: FontWeight.w800),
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

  /// Four numbers at a glance: what is kept, waiting, set aside and noted.
  Widget _glance() {
    final all = moments.all;
    final kept = all.where((m) => m.state == MomentState.confirmed).length;
    final waiting = all.where((m) => m.state == MomentState.pending).length;
    final aside = all.where((m) => m.state == MomentState.hidden).length;
    final notes = chat == null
        ? 0
        : chat!.conversations.where((c) => c.hasSummary).length;
    return IntrinsicHeight(
      key: const ValueKey('memory-glance'),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StatTile(
            value: '$kept',
            label: 'kept',
            color: const Color(0xFF4F8A52),
            icon: Icons.bookmark_rounded,
          ),
          const SizedBox(width: 8),
          StatTile(
            value: '$waiting',
            label: 'waiting',
            color: const Color(0xFFD98A12),
            icon: Icons.hourglass_empty_rounded,
          ),
          const SizedBox(width: 8),
          StatTile(
            value: '$aside',
            label: 'set aside',
            color: const Color(0xFF8A7B67),
            icon: Icons.visibility_off_outlined,
          ),
          if (chat != null) ...[
            const SizedBox(width: 8),
            StatTile(
              value: '$notes',
              label: 'chat notes',
              color: const Color(0xFF6E73C8),
              icon: Icons.sticky_note_2_outlined,
            ),
          ],
        ],
      ),
    );
  }

  /// Short summaries of long conversations, kept so a chat can be picked up
  /// again. Shown with the conversation they belong to, each one deletable.
  List<Widget> _notes(BuildContext context) {
    final noted = [
      for (final c in chat!.conversations)
        if (c.hasSummary && _matchesText([c.title, c.summary!])) c,
    ];
    if (noted.isEmpty) return const [];
    return [
      const KitLabel('NOTES ON LONG CONVERSATIONS'),
      KitCard(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 16),
        child: Column(
          key: const ValueKey('conversation-notes'),
          children: [
            for (var i = 0; i < noted.length; i++) ...[
              if (i > 0) const Divider(height: 1, color: _line),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const IconTile(
                      icon: Icons.sticky_note_2_outlined,
                      color: Color(0xFF6E73C8),
                      size: 36,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          HighlightedText(
                            noted[i].title,
                            query: _searchQuery,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: _muted,
                            ),
                          ),
                          const SizedBox(height: 4),
                          HighlightedText(
                            noted[i].summary!,
                            query: _searchQuery,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              height: 1.45,
                              color: _ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      key: ValueKey('forget-note-${noted[i].id}'),
                      tooltip: 'Forget this note',
                      onPressed: () => chat!.clearSummary(noted[i].id),
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        size: 20,
                        color: _muted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(4, 8, 4, 0),
        child: Text(
          'Forgetting a note never removes the messages themselves.',
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            height: 1.5,
            color: _muted,
          ),
        ),
      ),
    ];
  }

  Widget _snippetCard(BuildContext context) {
    final on = memory.snippetOn;
    final snippet = on ? memory.snippet() : memory.previewSnippet();
    return KitCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _switchRow(
            key: const ValueKey('snippet-switch'),
            icon: Icons.person_outline_rounded,
            color: const Color(0xFF4F8A52),
            title: 'Your style note',
            subtitle:
                'Your tone, and what has felt heavy or light. Never numbers or app names.',
            value: on,
            onChanged: (v) => v
                ? consent.grant(ConsentKey.profileSnippet)
                : consent.revoke(ConsentKey.profileSnippet),
          ),
          const SizedBox(height: 12),
          _bubble(
            key: const ValueKey('snippet-preview'),
            heading: on
                ? 'Sol is told:'
                : 'If you turn this on, Sol would be told:',
            text: snippet.isEmpty
                ? 'Nothing yet. Not enough to say.'
                : snippet.text,
            dim: !on,
          ),
        ],
      ),
    );
  }

  Widget _userFactsCard(BuildContext context, UserFactsController uf) {
    final on = memory.snippetOn;
    final facts = [
      for (final f in uf.facts)
        if (_matchesText([f.text])) f,
    ];
    return KitCard(
      key: const ValueKey('user-facts-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const IconTile(
                icon: Icons.badge_outlined,
                color: Color(0xFF6E73C8),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'What Sol has learned about you',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: _ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      on
                          ? 'Only relevant details go into each chat.'
                          : 'Kept encrypted on this phone; shared only when your note above is on.',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                        color: _soft,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey('add-user-fact'),
                tooltip: 'Add detail',
                onPressed: () async {
                  final text = await _askText(
                    context,
                    initial: '',
                    title: 'Add a detail about you',
                  );
                  if (text != null) await uf.addManual(text);
                },
                icon: const Icon(Icons.add_rounded, color: Color(0xFF6E73C8)),
              ),
            ],
          ),
          if (uf.identitySummary.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              key: const ValueKey('user-identity-summary'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: on ? const Color(0xFFF6F6FC) : const Color(0xFFF7F3EA),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _line),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'IDENTITY PORTRAIT',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.6,
                            color: Color(0xFF5D62B5),
                          ),
                        ),
                        const SizedBox(height: 4),
                        HighlightedText(
                          uf.identitySummary,
                          query: _searchQuery,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            height: 1.45,
                            color: _ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('clear-identity-summary'),
                    tooltip: 'Clear summary',
                    visualDensity: VisualDensity.compact,
                    onPressed: uf.clearIdentitySummary,
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 17,
                      color: _muted,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          if (facts.isEmpty)
            Text(
              uf.facts.isEmpty
                  ? 'Nothing saved yet. Sol remembers facts you mention, never clinical guesses.'
                  : 'No learned details match your search.',
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                height: 1.45,
                color: _muted,
              ),
            )
          else ...[
            for (var i = 0; i < facts.length; i++) ...[
              if (i > 0) const Divider(height: 1, color: _line),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: HighlightedText(
                        facts[i].text,
                        query: _searchQuery,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _ink,
                        ),
                      ),
                    ),
                    IconButton(
                      key: ValueKey('pin-user-fact-${facts[i].id}'),
                      tooltip: facts[i].pinned ? 'Unpin' : 'Pin',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => uf.togglePin(facts[i].id),
                      icon: Icon(
                        facts[i].pinned
                            ? Icons.push_pin_rounded
                            : Icons.push_pin_outlined,
                        size: 17,
                        color: facts[i].pinned
                            ? const Color(0xFFB57A12)
                            : _muted,
                      ),
                    ),
                    IconButton(
                      key: ValueKey('delete-user-fact-${facts[i].id}'),
                      tooltip: 'Remove detail',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => uf.deleteFact(facts[i].id),
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 17,
                        color: _muted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const ValueKey('clear-all-user-facts'),
                onPressed: uf.forgetAll,
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFFB5503C),
                ),
                child: const Text(
                  'Clear learned details',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _emotionCard(BuildContext context) {
    final on = consent.isGranted(ConsentKey.emotionEstimate);
    return KitCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _switchRow(
            key: const ValueKey('emotion-switch'),
            icon: Icons.graphic_eq_rounded,
            color: const Color(0xFFD9674A),
            title: 'Let Sol notice how I sound',
            subtitle:
                'A weak guess from your voice and words, never a diagnosis. Voice never kept.',
            value: on,
            onChanged: (v) => v
                ? consent.grant(ConsentKey.emotionEstimate)
                : consent.revoke(ConsentKey.emotionEstimate),
          ),
          const SizedBox(height: 12),
          _bubble(
            key: const ValueKey('emotion-preview'),
            heading: on
                ? 'Sol is told, at most:'
                : 'If you turn this on, Sol would be told, at most:',
            text:
                'One private line, e.g. "may sound a bit low, weak guess". '
                'Never your voice or a label like "depressed"; nothing when unsure.',
            dim: !on,
          ),
        ],
      ),
    );
  }

  Widget _faceCard(BuildContext context) {
    final on = consent.isGranted(ConsentKey.faceFeatures);
    return KitCard(
      child: _switchRow(
        key: const ValueKey('face-switch'),
        icon: Icons.face_retouching_natural_rounded,
        color: const Color(0xFF6E73C8),
        title: 'Let Sol read my face',
        subtitle:
            'Camera on only, read live, never saved. Also turns on "notice how I sound".',
        value: on,
        onChanged: (v) async {
          if (v) {
            if (!consent.isGranted(ConsentKey.emotionEstimate)) {
              await consent.grant(ConsentKey.emotionEstimate);
            }
            await consent.grant(ConsentKey.faceFeatures);
          } else {
            await consent.revoke(ConsentKey.faceFeatures);
          }
        },
      ),
    );
  }

  Widget _momentsToldCard(BuildContext context) {
    final on = memory.momentsOn;
    final lines = memory.previewMomentLines();
    return KitCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _switchRow(
            key: const ValueKey('moments-switch'),
            icon: Icons.bookmark_border_rounded,
            color: const Color(0xFFB57A12),
            title: 'Let Sol remember my moments',
            subtitle:
                'Your latest kept moments, word for word, when they relate to the chat.',
            value: on,
            onChanged: (v) => v
                ? consent.grant(ConsentKey.memoryMoments)
                : consent.revoke(ConsentKey.memoryMoments),
          ),
          const SizedBox(height: 12),
          _bubble(
            key: const ValueKey('moments-preview'),
            heading: on
                ? 'Sol is told:'
                : 'If you turn this on, Sol would be told:',
            text: lines.isEmpty
                ? 'Nothing yet. Moments you keep will appear here.'
                : [for (final l in lines) '• $l'].join('\n'),
            dim: !on,
          ),
        ],
      ),
    );
  }

  /// What Sol would be told, as a speech bubble from a small sun, so it reads as a message and not a setting.
  Widget _bubble({
    required Key key,
    required String heading,
    required String text,
    required bool dim,
  }) => Row(
    key: key,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Container(
        width: 26,
        height: 26,
        margin: const EdgeInsets.only(top: 2),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            colors: [
              const Color(0xFFFFD27A).withValues(alpha: dim ? 0.5 : 1),
              const Color(0xFFFFA23A).withValues(alpha: dim ? 0.5 : 1),
            ],
          ),
        ),
        child: const Icon(
          Icons.wb_sunny_rounded,
          size: 15,
          color: Colors.white,
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF8EA),
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(4),
              topRight: Radius.circular(18),
              bottomLeft: Radius.circular(18),
              bottomRight: Radius.circular(18),
            ),
            border: Border.all(color: const Color(0xFFF6E7C4)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                heading,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: _muted,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                text,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  height: 1.5,
                  color: dim ? _soft.withValues(alpha: 0.75) : _ink,
                ),
              ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _switchRow({
    required Key key,
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => SettingRow(
    icon: icon,
    color: color,
    title: title,
    subtitle: subtitle,
    trailing: Switch(key: key, value: value, onChanged: onChanged),
  );

  Widget _searchBar() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFFFFDF6),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _line),
      ),
      child: TextField(
        key: const ValueKey('memory-search-field'),
        controller: _searchController,
        onChanged: (v) => setState(() => _searchQuery = v),
        style: const TextStyle(
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          color: _ink,
        ),
        decoration: InputDecoration(
          hintText: 'Search moments & notes...',
          hintStyle: const TextStyle(fontSize: 13, color: _muted),
          prefixIcon: const Icon(Icons.search_rounded, size: 18, color: _muted),
          suffixIcon: _searchQuery.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('memory-search-clear'),
                  onPressed: () {
                    _searchController.clear();
                    setState(() => _searchQuery = '');
                  },
                  icon: const Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: _muted,
                  ),
                ),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 11,
          ),
        ),
      ),
    );
  }

  Widget _momentList(BuildContext context) {
    final all = moments.all;
    if (all.isEmpty) {
      return const KitCard(
        child: Row(
          children: [
            IconTile(
              icon: Icons.bookmark_add_outlined,
              color: Color(0xFFB57A12),
            ),
            SizedBox(width: 14),
            Expanded(
              child: Text(
                'No moments yet. Sol may ask about good ones. Only what you say yes to is kept.',
                key: ValueKey('moments-empty'),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  height: 1.5,
                  color: _soft,
                ),
              ),
            ),
          ],
        ),
      );
    }
    final visible =
        [
          for (final m in all)
            if (_matchesText([m.text, m.moodWord ?? '', m.state.name])) m,
        ]..sort((a, b) {
          if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
          return 0;
        });
    if (visible.isEmpty) {
      return const KitCard(
        child: Text(
          'No kept moments match your search.',
          key: ValueKey('moments-search-empty'),
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: _soft,
          ),
        ),
      );
    }
    return Column(
      children: [
        for (final m in visible)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _momentRow(context, m),
          ),
      ],
    );
  }

  Widget _momentRow(BuildContext context, MemoryMoment m) {
    final (label, color) = switch (m.state) {
      MomentState.pending => ('Waiting for your yes', const Color(0xFFB57A12)),
      MomentState.confirmed => ('Kept', const Color(0xFF3F823B)),
      MomentState.hidden => ('Set aside', const Color(0xFF8A7B67)),
    };
    final date = DateTime.tryParse(m.occurredOn);
    return Container(
      key: ValueKey('moment-row-${m.id}'),
      decoration: BoxDecoration(
        color: m.state == MomentState.hidden
            ? const Color(0xFFF7F3EA)
            : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _line),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 6,
              decoration: BoxDecoration(
                color: color,
                borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(20),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    HighlightedText(
                      m.text,
                      query: _searchQuery,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        height: 1.45,
                        color: _ink,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (m.pinned)
                          Container(
                            key: ValueKey('moment-pin-badge-${m.id}'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFE5B4),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.push_pin_rounded,
                                  size: 11,
                                  color: Color(0xFF7D5007),
                                ),
                                SizedBox(width: 3),
                                Text(
                                  'Pinned',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFF7D5007),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        Text(
                          '$label${date == null ? '' : '  ·  ${date.day} ${_months[date.month - 1]}'}'
                          '${m.editedByUser ? '  ·  edited' : ''}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: color,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            PopupMenuButton<String>(
              key: ValueKey('moment-menu-${m.id}'),
              icon: const Icon(Icons.more_horiz_rounded, color: _muted),
              onSelected: (action) => _act(context, m, action),
              itemBuilder: (_) => [
                if (m.state == MomentState.pending)
                  const PopupMenuItem(value: 'keep', child: Text('Keep it')),
                if (m.state == MomentState.confirmed)
                  PopupMenuItem(
                    value: 'pin',
                    child: Text(m.pinned ? 'Unpin from Sol' : 'Pin for Sol'),
                  ),
                const PopupMenuItem(
                  value: 'edit',
                  child: Text('Change the words'),
                ),
                if (m.state == MomentState.confirmed)
                  const PopupMenuItem(value: 'hide', child: Text('Set aside')),
                if (m.state == MomentState.hidden)
                  const PopupMenuItem(
                    value: 'unhide',
                    child: Text('Bring it back'),
                  ),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _act(BuildContext context, MemoryMoment m, String action) async {
    switch (action) {
      case 'keep':
        await moments.confirm(m.id);
      case 'pin':
        await moments.togglePin(m.id);
      case 'hide':
        await moments.hide(m.id);
      case 'unhide':
        await moments.unhide(m.id);
      case 'delete':
        await moments.delete(m.id);
      case 'edit':
        final text = await _askText(
          context,
          initial: m.text,
          title: 'Change the words',
        );
        if (text != null) await moments.edit(m.id, text);
    }
  }

  Widget _addButton(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: OutlinedButton.icon(
      key: const ValueKey('add-moment'),
      onPressed: () async {
        final text = await _askText(
          context,
          initial: '',
          title: 'Add a moment',
        );
        if (text != null) await moments.addManual(text);
      },
      icon: const Icon(Icons.add_rounded, size: 18),
      label: const Text('Add a moment myself'),
    ),
  );

  Widget _askingCard() => KitCard(
    child: _switchRow(
      key: const ValueKey('asking-switch'),
      icon: Icons.chat_bubble_outline_rounded,
      color: const Color(0xFFD9674A),
      title: 'Ask before remembering',
      subtitle:
          'Sol may ask about a good moment. Nothing is kept without your yes.',
      value: !profileController.profile.momentPromptsMuted,
      onChanged: (asking) => profileController.setMomentPromptsMuted(!asking),
    ),
  );

  List<Widget> _personalizationSection(BuildContext context) {
    final profile = memory.personalization?.call();
    final pulse = lifePulse;
    final lines = <String>[];
    if (profile != null) {
      if (profile.isCalibrated && profile.rulesByBucket.isNotEmpty) {
        final rules = profile.rulesByBucket.values
            .map((r) => '${r.predictedBucket} -> ${r.preferredMood}')
            .join(', ');
        lines.add('Personal mood hints active ($rules).');
      } else {
        lines.add(
          'Reviews learned: ${profile.totalReviewedMoods} of 5 needed before personal reading hints turn on.',
        );
      }
      if (profile.recurringShiftContexts.isNotEmpty) {
        final top = profile.recurringShiftContexts
            .take(2)
            .map((e) => e.context.toLowerCase())
            .join(' & ');
        lines.add('Recurring shift contexts: $top.');
      }
      if (profile.helpfulTags.isNotEmpty) {
        lines.add('Often helpful: ${profile.helpfulTags.take(2).join(', ')}.');
      }
    } else {
      lines.add('Mood readings and trends teach Sol your patterns.');
    }

    return [
      const SizedBox(height: 18),
      const KitLabel('HOW SOL ADAPTS TO YOU'),
      const SizedBox(height: 8),
      KitCard(
        key: const ValueKey('personalization-summary-card'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < lines.length; i++) ...[
              if (i > 0) const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 3),
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      size: 14,
                      color: Color(0xFF9C6615),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      lines[i],
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.45,
                        color: _ink,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (pulse != null) ...[
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Divider(height: 1, color: _line),
              ),
              ListenableBuilder(
                listenable: pulse,
                builder: (context, _) {
                  final fresh = pulse.latestFreshSignal;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _switchRow(
                        key: const ValueKey('life-pulse-switch'),
                        icon: Icons.favorite_border_rounded,
                        color: const Color(0xFF3F9A7C),
                        title: 'Gentle check-ins',
                        subtitle:
                            'About every 36 hours: is all alright, or on your mind?',
                        value: pulse.enabled,
                        onChanged: pulse.setEnabled,
                      ),
                      if (fresh != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF6FAF7),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0x283F9A7C)),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  fresh.note == null || fresh.note!.isEmpty
                                      ? 'Recent check-in: ${fresh.moodTag}'
                                      : 'Recent note: "${fresh.note}"',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: _soft,
                                  ),
                                ),
                              ),
                              TextButton(
                                key: const ValueKey('life-pulse-clear-btn'),
                                onPressed: pulse.clearAll,
                                child: const Text('Clear note'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    ];
  }

  Future<String?> _askText(
    BuildContext context, {
    required String initial,
    required String title,
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          key: const ValueKey('moment-dialog-field'),
          controller: controller,
          autofocus: true,
          maxLines: 3,
          minLines: 1,
          maxLength: MemoryMoment.maxLength,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('moment-dialog-save'),
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmForgetAll(BuildContext context) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Forget all your moments?'),
        content: const Text(
          'This removes every moment on this phone. It cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep them'),
          ),
          FilledButton(
            key: const ValueKey('forget-all-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Forget all'),
          ),
        ],
      ),
    );
    if (sure == true) await moments.deleteAll();
  }
}
