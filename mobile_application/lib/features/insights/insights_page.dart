import 'package:flutter/material.dart';

import '../../core/constants/moods.dart';
import '../../core/theme/solace_palette.dart';
import '../../domain/capacity/mood_trend.dart';
import '../../domain/insights/mood_insights.dart';
import '../footprint/break_prompt_controller.dart';
import '../footprint/phone_patterns_controller.dart';
import '../profile/profile_controller.dart';
import '../sessions/session_controller.dart';
import '../suggestions/suggestion_controller.dart';
import 'helps_tab.dart';
import 'insight_banner.dart';
import 'mood_tab.dart';
import 'phone_tab.dart';
import 'weeks_tab.dart';

/// The two trend views stay mounted once visited. Optional sections open on
/// their own routes so Back returns to the same position and graph selection.
class InsightsPage extends StatefulWidget {
  const InsightsPage({
    required this.sessionController,
    this.suggestionController,
    this.phonePatterns,
    this.profileController,
    this.breakPrompts,
    this.momentsTab,
    this.ideaActions,
    this.clock,
    this.tabRequest,
    super.key,
  });

  /// Lets something outside (the Today recap card) ask for a tab by id.
  final ValueNotifier<String?>? tabRequest;

  final SessionController sessionController;

  /// Enables What helps under Explore more.
  final SuggestionController? suggestionController;

  /// With [profileController], enables the phone summary.
  final PhonePatternsController? phonePatterns;
  final ProfileController? profileController;
  final BreakPromptController? breakPrompts;

  /// The "Moments" tab's content, when that feature is available.
  final Widget? momentsTab;

  /// What the Helps tab's "Want to try something?" card does. Without it the card is not shown.
  final IdeaActions? ideaActions;
  final DateTime Function()? clock;

  @override
  State<InsightsPage> createState() => _InsightsPageState();
}

class _Destination {
  const _Destination(this.id, this.label, this.icon, this.tint, this.accent);
  final String id;
  final String label;
  final IconData icon;
  final Color tint;
  final Color accent;
}

class _InsightsPageState extends State<InsightsPage> {
  String _selected = 'mood';
  final _scroll = {'mood': ScrollController(), 'weeks': ScrollController()};
  final _visited = <String>{};

  @override
  void initState() {
    super.initState();
    final request = widget.tabRequest?.value;
    if (request == 'weeks') _selected = 'weeks';
    _visited.add(_selected);
    widget.tabRequest?.addListener(_onTabRequest);
  }

  @override
  void didUpdateWidget(InsightsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tabRequest != widget.tabRequest) {
      oldWidget.tabRequest?.removeListener(_onTabRequest);
      widget.tabRequest?.addListener(_onTabRequest);
      _onTabRequest();
    }
  }

  @override
  void dispose() {
    widget.tabRequest?.removeListener(_onTabRequest);
    for (final controller in _scroll.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _onTabRequest() {
    final id = widget.tabRequest?.value;
    if (id == 'weeks' || id == 'mood') _select(id!);
  }

  void _select(String id) {
    if (_selected == id) return;
    setState(() {
      _selected = id;
      _visited.add(id);
    });
  }

  List<_Destination> get _extras => [
    if (widget.suggestionController != null)
      const _Destination(
        'helps',
        'What helps',
        Icons.favorite_rounded,
        Color(0xFFE3F0DE),
        Color(0xFF477450),
      ),
    if (widget.phonePatterns != null && widget.profileController != null)
      const _Destination(
        'phone',
        'Phone patterns',
        Icons.smartphone_rounded,
        Color(0xFFE1ECF9),
        Color(0xFF415E8F),
      ),
    if (widget.momentsTab != null)
      const _Destination(
        'moments',
        'Saved moments',
        Icons.auto_awesome_rounded,
        Color(0xFFE8E5FC),
        Color(0xFF57558C),
      ),
  ];

  Widget _content(String id) => switch (id) {
    'helps' => HelpsTab(
      suggestionController: widget.suggestionController!,
      ideaActions: widget.ideaActions,
      moodScores: dailyMoodScores(
        sessions: widget.sessionController.sessions,
        now: (widget.clock ?? DateTime.now)(),
        days: 7,
      ),
      clock: widget.clock,
    ),
    'phone' => PhoneTab(
      phonePatterns: widget.phonePatterns!,
      profileController: widget.profileController!,
      breakPrompts: widget.breakPrompts,
      clock: widget.clock,
    ),
    'weeks' => WeeksTab(
      sessionController: widget.sessionController,
      suggestionController: widget.suggestionController,
      goals: widget.phonePatterns?.goals,
      clock: widget.clock,
    ),
    'moments' => widget.momentsTab!,
    _ => MoodTab(
      sessionController: widget.sessionController,
      phonePatterns: widget.phonePatterns,
      clock: widget.clock,
    ),
  };

  void _open(_Destination tab) {
    final content = _content(tab.id);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) {
          final colors = SolaceColors.from(context);
          return Scaffold(
            backgroundColor: colors.subtleSurface,
            appBar: AppBar(
              backgroundColor: colors.subtleSurface,
              foregroundColor: colors.ink,
              scrolledUnderElevation: 0,
              centerTitle: true,
              title: Text(
                tab.label,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            body: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 36),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: content,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final extras = _extras;
    return Scaffold(
      backgroundColor: colors.subtleSurface,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 684),
            child: Column(
              children: [
                ListenableBuilder(
                  listenable: _scroll[_selected]!,
                  builder: (context, _) {
                    final scroll = _scroll[_selected]!;
                    final t = scroll.hasClients
                        ? (scroll.offset / 80).clamp(0.0, 1.0)
                        : 0.0;
                    return Padding(
                      padding: EdgeInsets.fromLTRB(
                        22,
                        8 - 6 * t,
                        14,
                        8 - 6 * t,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              header: true,
                              child: Text(
                                'Insights',
                                style: TextStyle(
                                  fontSize: 30 - 11 * t,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -.7,
                                  color: colors.ink,
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'How this is made',
                            onPressed: () => _showAboutSheet(context),
                            icon: Icon(
                              Icons.info_outline_rounded,
                              color: colors.mutedInk,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 22),
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: colors.chipSurface,
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Row(
                    children: [
                      for (final id in ['mood', 'weeks'])
                        Expanded(
                          child: Semantics(
                            selected: _selected == id,
                            child: TextButton(
                              key: ValueKey('insights-tab-$id'),
                              onPressed: () => _select(id),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 48),
                                foregroundColor: colors.ink,
                                backgroundColor: _selected == id
                                    ? colors.surface
                                    : Colors.transparent,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              child: Text(
                                id == 'mood' ? 'Mood' : 'Weeks',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: IndexedStack(
                    index: _selected == 'mood' ? 0 : 1,
                    sizing: StackFit.expand,
                    children: [
                      for (final id in ['mood', 'weeks'])
                        if (!_visited.contains(id))
                          const SizedBox.shrink()
                        else
                          TickerMode(
                            enabled: id == _selected,
                            child: SingleChildScrollView(
                              controller: _scroll[id],
                              key: PageStorageKey('insights-scroll-$id'),
                              primary: false,
                              padding: const EdgeInsets.fromLTRB(
                                22,
                                14,
                                22,
                                120,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  ListenableBuilder(
                                    listenable: widget.sessionController,
                                    builder: (_, __) => _summary(id),
                                  ),
                                  _content(id),
                                  if (extras.isNotEmpty)
                                    _explore(extras, colors),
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
        ),
      ),
    );
  }

  Widget _explore(List<_Destination> extras, SolaceColors colors) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 24),
      Semantics(
        header: true,
        child: Text(
          'Explore more',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: colors.ink,
          ),
        ),
      ),
      const SizedBox(height: 10),
      Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (final tab in extras) ...[
              if (tab != extras.first)
                Divider(height: 1, indent: 70, color: colors.border),
              ListTile(
                key: ValueKey('insights-tab-${tab.id}'),
                leading: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: tab.tint,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(tab.icon, color: tab.accent),
                ),
                title: Text(
                  tab.label,
                  style: TextStyle(
                    color: colors.ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: Text(switch (tab.id) {
                  'helps' => 'How your mood changed after activities',
                  'phone' => 'Weekly screen time summary',
                  _ => 'Revisit moments you kept',
                }, style: TextStyle(color: colors.mutedInk, fontSize: 13)),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: colors.mutedInk,
                ),
                onTap: () => _open(tab),
              ),
            ],
          ],
        ),
      ),
    ],
  );

  Widget _summary(String id) {
    final now = (widget.clock ?? DateTime.now)();
    final weekly = id == 'weeks';
    final days = moodStrip(
      widget.sessionController.sessions,
      now,
      days: weekly ? 7 : 30,
    );
    final counts = <String, int>{};
    for (final d in days) {
      if (d.mood != null) {
        counts.update(d.mood!, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final privateCount = days.fold<int>(
      0,
      (n, d) => n + d.privateEntries.length,
    );
    if (privateCount > 0) {
      final attended = days
          .where(
            (d) =>
                d.privateEntries.isNotEmpty ||
                d.entries.isNotEmpty ||
                d.unsure.isNotEmpty ||
                d.unread.isNotEmpty,
          )
          .length;
      return InsightBanner(
        tone: weekly ? InsightTone.weeks : InsightTone.mood,
        label: weekly ? 'Last 7 days' : 'Last 30 days',
        title:
            'Journaled on $attended of ${days.length} days · $privateCount private ${privateCount == 1 ? "entry" : "entries"}',
      );
    }
    if (counts.isEmpty) return const SizedBox.shrink();
    final n = counts.values.reduce((a, b) => a + b);
    final most = counts.values.reduce((a, b) => a > b ? a : b);
    final top = counts.keys.where((word) => counts[word] == most);
    final title = weekly && n == 7
        ? 'You checked in every day this past week'
        : !weekly && top.length == 1 && most > 1
        ? '${Moods.display(top.first)} was your most frequent daily mood'
        : 'You logged a mood on $n of the last ${days.length} days';
    return InsightBanner(
      tone: weekly ? InsightTone.weeks : InsightTone.mood,
      label: weekly ? 'Last 7 days' : 'Last 30 days',
      title: title,
    );
  }

  void _showAboutSheet(BuildContext context) {
    final palette = SolaceColors.from(context);
    Widget row(IconData icon, String title, String detail) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 17),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 23, color: palette.bannerInk),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    detail,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.48,
                      color: palette.mutedInk,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.surface,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 0, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'How insights are built',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: palette.ink,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              row(
                Icons.smartphone_rounded,
                'On your phone',
                'Solace builds trends on this device from your check-ins and any phone patterns you enable.',
              ),
              Divider(height: 1, color: palette.border),
              row(
                Icons.edit_outlined,
                'Your call',
                'Voice and camera readings are estimates. Open an entry to correct one.',
              ),
              Divider(height: 1, color: palette.border),
              row(
                Icons.spa_outlined,
                'What helped you',
                'Feeling better after an activity can bring similar ideas back. Skip any you don’t want.',
              ),
            ],
          ),
        ),
      ),
    );
  }
}
