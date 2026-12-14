import 'package:flutter/material.dart';

import '../../core/theme/typography.dart';
import '../../core/models/consent.dart';
import '../../core/models/memory_moment.dart';
import '../../core/theme/solace_palette.dart';
import '../../core/widgets/visual_kit.dart';
import '../../core/widgets/detail_disclosure.dart';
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
  int _tab = 0;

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
        builder: (context, _) => HeroPageList(
          padding: EdgeInsets.zero,
          children: [
            const PageHero(
              scene: HeroScene.memory,
              title: 'What Sol remembers',
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    children: [
                      for (final (i, label) in const [
                        'Moments',
                        'Sharing',
                        'Settings',
                      ].indexed)
                        Semantics(
                          selected: _tab == i,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border(
                                bottom: BorderSide(
                                  color: _tab == i
                                      ? colors.bannerInk
                                      : colors.border,
                                  width: _tab == i ? 2 : 1,
                                ),
                              ),
                            ),
                            child: TextButton(
                              key: ValueKey('memory-tab-$i'),
                              style: TextButton.styleFrom(
                                foregroundColor: _tab == i
                                    ? colors.bannerInk
                                    : colors.mutedInk,
                              ),
                              onPressed: () {
                                FocusScope.of(context).unfocus();
                                if (i != _tab) {
                                  setState(() {
                                    _tab = i;
                                    _searchQuery = '';
                                    _searchController.clear();
                                  });
                                }
                              },
                              child: Text(label),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  if (_tab == 0) ...[
                    Text(
                      memory.momentsOn
                          ? 'Relevant saved moments can be shared with Sol.'
                          : 'Saved moments stay on this phone.',
                      style: TextStyle(color: colors.mutedInk),
                    ),
                    const SizedBox(height: 12),
                    if (moments.all.isNotEmpty ||
                        (chat?.conversations.any((c) => c.hasSummary) ?? false))
                      _searchBar(),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Your moments',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: colors.ink,
                            ),
                          ),
                        ),
                        _addButton(context),
                      ],
                    ),
                    _momentList(context),
                    if (chat != null) ..._notes(context),
                  ] else if (_tab == 1) ...[
                    _snippetCard(context),
                    if (memory.userFacts != null)
                      DetailDisclosure(
                        title: 'Learned details',
                        child: Column(
                          children: [
                            _searchBar(facts: true),
                            _userFactsCard(context, memory.userFacts!),
                          ],
                        ),
                      ),
                    _momentsToldCard(context),
                    const KitLabel('READINGS'),
                    _emotionCard(context),
                    _faceCard(context),
                  ] else ...[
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
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _notes(BuildContext context) {
    final noted = [
      for (final c in chat!.conversations)
        if (c.hasSummary && _matchesText([c.title, c.summary!])) c,
    ];
    if (noted.isEmpty) return const [];
    return [
      DetailDisclosure(
        title: 'Long chat notes',
        child: Padding(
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
      ),
    ];
  }

  Widget _snippetCard(BuildContext context) {
    final on = memory.snippetOn;
    final snippet = on ? memory.snippet() : memory.previewSnippet();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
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
          _preview(
            key: const ValueKey('snippet-preview'),
            heading: on
                ? 'Sol is told:'
                : 'If you turn this on, Sol would be told:',
            text: snippet.isEmpty
                ? 'Nothing yet. Not enough to say.'
                : snippet.text,
            title: 'Preview your note',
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _switchRow(
            key: const ValueKey('emotion-switch'),
            icon: Icons.graphic_eq_rounded,
            color: const Color(0xFFD9674A),
            title: 'Voice and text readings',
            subtitle:
                'Estimate mood on this phone. Private journals are excluded.',
            value: on,
            onChanged: (v) => v
                ? consent.grant(ConsentKey.emotionEstimate)
                : consent.revoke(ConsentKey.emotionEstimate),
          ),
          const SizedBox(height: 12),
          _preview(
            key: const ValueKey('emotion-preview'),
            heading: consent.isGranted(ConsentKey.chatToneHint)
                ? 'Chat tone sharing is on'
                : 'Chat tone sharing is off',
            text:
                'With separate permission, Sol can receive a tentative hint about a new chat message. Change this in Permissions & privacy.',
            title: 'What Sol may receive',
          ),
        ],
      ),
    );
  }

  Widget _faceCard(BuildContext context) {
    final on = consent.isGranted(ConsentKey.faceFeatures);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: _switchRow(
        key: const ValueKey('face-switch'),
        icon: Icons.face_retouching_natural_rounded,
        color: const Color(0xFF6E73C8),
        title: 'Notice my face',
        subtitle:
            'Expressions are estimated locally. Also enables voice and text readings.',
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _switchRow(
            key: const ValueKey('moments-switch'),
            icon: Icons.bookmark_border_rounded,
            color: const Color(0xFFB57A12),
            title: 'Share saved moments',
            subtitle:
                'Your latest kept moments, word for word, when they relate to the chat.',
            value: on,
            onChanged: (v) => v
                ? consent.grant(ConsentKey.memoryMoments)
                : consent.revoke(ConsentKey.memoryMoments),
          ),
          const SizedBox(height: 12),
          _preview(
            key: const ValueKey('moments-preview'),
            heading: on
                ? 'Sol is told:'
                : 'If you turn this on, Sol would be told:',
            text: lines.isEmpty
                ? 'Nothing yet. Moments you keep will appear here.'
                : [for (final l in lines) '• $l'].join('\n'),
            title: 'Preview shared moments',
          ),
        ],
      ),
    );
  }

  Widget _preview({
    required Key key,
    required String heading,
    required String text,
    required String title,
  }) => DetailDisclosure(
    key: key,
    title: title,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(heading, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text(
          text,
          style: TextStyle(
            color: SolaceColors.from(context).mutedInk,
            height: 1.5,
          ),
        ),
      ],
    ),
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

  Widget _searchBar({bool facts = false}) {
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
          hintText: facts
              ? 'Search learned details'
              : 'Search moments and notes',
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
    final colors = SolaceColors.from(context);
    return DecoratedBox(
      key: ValueKey('moment-row-${m.id}'),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  HighlightedText(
                    m.text,
                    query: _searchQuery,
                    style: TextStyle(
                      fontFamily: solaceDisplayFamily,
                      fontSize: 18,
                      height: 1.45,
                      color: colors.ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Icon(
                        Icons.circle,
                        color: color,
                        size: 9,
                        key: ValueKey('moment-state-${m.id}'),
                      ),
                      Text(
                        '$label${date == null ? '' : ' · ${date.day} ${_months[date.month - 1]}'}${m.editedByUser ? ' · edited' : ''}',
                        style: TextStyle(fontSize: 13, color: colors.mutedInk),
                      ),
                      if (m.pinned)
                        Text(
                          'Pinned',
                          key: ValueKey('moment-pin-badge-${m.id}'),
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: colors.bannerInk,
                          ),
                        ),
                    ],
                  ),
                ],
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

  Widget _addButton(BuildContext context) => IconButton(
    tooltip: 'Add a moment',
    key: const ValueKey('add-moment'),
    onPressed: () async {
      final text = await _askText(context, initial: '', title: 'Add a moment');
      if (text != null) await moments.addManual(text);
    },
    icon: const Icon(Icons.add_rounded),
  );

  Widget _askingCard() => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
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
          '${profile.totalReviewedMoods} of 5 mood reviews. Personal hints start after five reviews.',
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

    final fresh = pulse?.latestFreshSignal;
    return [
      if (pulse != null) ...[
        const Divider(),
        _switchRow(
          key: const ValueKey('life-pulse-switch'),
          icon: Icons.favorite_border_rounded,
          color: const Color(0xff3f9a7c),
          title: 'Gentle check-ins',
          subtitle: 'About every 36 hours.',
          value: pulse.enabled,
          onChanged: pulse.setEnabled,
        ),
        if (fresh != null)
          DetailDisclosure(
            title: 'Recent check-in',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  fresh.note?.trim().isNotEmpty == true
                      ? fresh.note!
                      : fresh.moodTag.replaceAll('_', ' '),
                ),
                TextButton(
                  key: const ValueKey('life-pulse-clear-btn'),
                  onPressed: pulse.clearAll,
                  child: const Text('Clear check-in history'),
                ),
              ],
            ),
          ),
      ],
      const SizedBox(height: 10),
      DetailDisclosure(
        key: const ValueKey('personalization-summary-card'),
        title: 'How Sol adapts',
        child: Text(
          lines.join('\n\n'),
          style: TextStyle(
            color: SolaceColors.from(context).mutedInk,
            height: 1.5,
          ),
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
