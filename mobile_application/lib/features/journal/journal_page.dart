import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/widgets/visual_kit.dart';
import '../../domain/personalization/personal_calibration.dart';

import '../../core/constants/moods.dart';

import '../../core/models/chat_conversation_record.dart';
import '../../core/models/session_input.dart';
import '../../core/models/session_record.dart';
import '../../core/theme/solace_palette.dart';
import '../sessions/session_controller.dart';
import '../insights/mood_tab.dart' show moodColors;
import '../checkin/check_in_mode_page.dart';
import 'reading_status.dart';
import '../../domain/journal/journal_search.dart';
import '../chat/highlighted_text.dart';
import '../consent/emotion_consent_sheets.dart';
import 'session_detail_page.dart';

class JournalPage extends StatefulWidget {
  const JournalPage({
    required this.sessionController,
    this.onChatAbout,
    this.latestChatForSession,
    this.onContinueChat,
    this.shellHandlesBack = false,
    super.key,
  });

  final bool shellHandlesBack;
  final SessionController sessionController;
  final void Function(SessionRecord session)? onChatAbout;
  final ChatConversationRecord? Function(String sessionId)?
  latestChatForSession;
  final void Function(String conversationId)? onContinueChat;

  static const _ink = Color(0xFF3A3125);

  @override
  State<JournalPage> createState() => JournalPageState();
}

/// What the journal is narrowed to. Empty sets and null dates mean "everything".
class JournalFilter {
  const JournalFilter({
    this.moods = const {},
    this.modes = const {},
    this.startDate,
    this.endDate,
  });

  /// Display words (Upbeat, Calm, Even, Low, Tense) or [notRead].
  final Set<String> moods;
  final Set<CaptureMode> modes;
  final DateTime? startDate;
  final DateTime? endDate;

  static const notRead = 'Not read yet';
  static const privateLabel = 'Private';
  static const moodWords = ['Upbeat', 'Calm', 'Even', 'Low', 'Tense'];

  bool get hasDateRange => startDate != null || endDate != null;

  bool get isActive => moods.isNotEmpty || modes.isNotEmpty || hasDateRange;

  bool matches(SessionRecord s) {
    if (startDate != null) {
      final floor = DateTime(startDate!.year, startDate!.month, startDate!.day);
      if (s.createdAt.isBefore(floor)) return false;
    }
    if (endDate != null) {
      final ceil = DateTime(
        endDate!.year,
        endDate!.month,
        endDate!.day,
        23,
        59,
        59,
        999,
      );
      if (s.createdAt.isAfter(ceil)) return false;
    }
    if (modes.isNotEmpty && !modes.contains(s.mode)) return false;
    if (moods.isEmpty) return true;
    final mood = s.effectiveMood;
    final word = s.isPrivate
        ? privateLabel
        : mood == null
        ? notRead
        : Moods.display(mood);
    return moods.contains(word);
  }
}

class JournalPageState extends State<JournalPage> {
  JournalFilter _filter = const JournalFilter();
  bool _searchOpen = false;
  String _searchQuery = '';
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();

  /// Multi-select: a long press starts it, a tap on an entry then toggles it, and
  /// the header offers select-all and a batch delete. Only visible entries count.
  bool _selecting = false;
  final Set<String> _selectedIds = {};

  SessionController get sessionController => widget.sessionController;

  static const _ink = JournalPage._ink;

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  List<SessionRecord> _visibleEntries(List<SessionRecord> all) => all
      .where((s) => _filter.matches(s) && matchesJournalQuery(s, _searchQuery))
      .toList();

  /// The shell owns system Back. A selection consumes it before tab navigation.
  bool cancelSelection() {
    if (!_selecting) return false;
    _exitSelection();
    return true;
  }

  void _exitSelection() {
    setState(() {
      _selecting = false;
      _selectedIds.clear();
    });
  }

  void _onEntryLongPress(SessionRecord session) {
    HapticFeedback.lightImpact();
    setState(() {
      _selecting = true;
      _selectedIds.add(session.id);
    });
  }

  void _onEntryTap(BuildContext context, SessionRecord session) {
    if (!_selecting) {
      _openSession(context, session);
      return;
    }
    setState(() {
      if (!_selectedIds.remove(session.id)) _selectedIds.add(session.id);
    });
  }

  void _selectAllVisible(List<SessionRecord> visible) {
    setState(() => _selectedIds.addAll(visible.map((s) => s.id)));
  }

  /// Asks once, then removes every selected entry with a single write.
  Future<void> _confirmDeleteSelected(List<SessionRecord> visible) async {
    final ids = [
      for (final s in visible)
        if (_selectedIds.contains(s.id)) s.id,
    ];
    if (ids.isEmpty) return;
    final count = ids.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey('journal-delete-dialog'),
        title: Text(count == 1 ? 'Delete 1 entry?' : 'Delete $count entries?'),
        content: const Text('This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('journal-delete-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await sessionController.deleteSessions(ids);
    if (mounted) _exitSelection();
  }

  Widget _selectionHeader(List<SessionRecord> visible) {
    final count = [
      for (final s in visible)
        if (_selectedIds.contains(s.id)) s,
    ].length;
    return Row(
      key: const ValueKey('journal-selection-header'),
      children: [
        IconButton(
          key: const ValueKey('journal-selection-close'),
          onPressed: _exitSelection,
          tooltip: 'Cancel selection',
          icon: const Icon(Icons.close_rounded, size: 20),
          style: IconButton.styleFrom(
            minimumSize: const Size(40, 40),
            maximumSize: const Size(40, 40),
            foregroundColor: const Color(0xFF6C5E50),
          ),
        ),
        Expanded(
          child: Text(
            '$count selected',
            key: const ValueKey('journal-selection-count'),
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: _ink,
            ),
          ),
        ),
        TextButton(
          key: const ValueKey('journal-select-all'),
          onPressed: visible.isEmpty ? null : () => _selectAllVisible(visible),
          child: const Text(
            'Select all',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: Color(0xFFB26E0F),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('journal-selection-delete'),
          onPressed: count == 0 ? null : () => _confirmDeleteSelected(visible),
          tooltip: 'Delete selected',
          icon: const Icon(Icons.delete_outline_rounded, size: 21),
          style: IconButton.styleFrom(
            minimumSize: const Size(40, 40),
            maximumSize: const Size(40, 40),
            foregroundColor: const Color(0xFFB4483A),
          ),
        ),
      ],
    );
  }

  void _toggleSearch() {
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen) {
        _searchQuery = '';
        _searchController.clear();
        _searchFocus.unfocus();
      }
    });
    if (_searchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
    }
  }

  void _clearAllFilters() {
    setState(() {
      _filter = const JournalFilter();
      _searchQuery = '';
      _searchController.clear();
      _searchOpen = false;
    });
    _searchFocus.unfocus();
  }

  String _shortDate(DateTime d) {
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
    return '${months[d.month - 1]} ${d.day}';
  }

  String? _rangeLabel() {
    final s = _filter.startDate;
    final e = _filter.endDate;
    if (s == null && e == null) return null;
    if (s != null && e != null) {
      if (s.year == e.year && s.month == e.month && s.day == e.day) {
        return _shortDate(s);
      }
      return '${_shortDate(s)} – ${_shortDate(e)}';
    }
    if (s != null) return 'From ${_shortDate(s)}';
    return 'Until ${_shortDate(e!)}';
  }

  void _removeFilter({String? mood, CaptureMode? mode, bool date = false}) {
    setState(() {
      _filter = JournalFilter(
        moods: {..._filter.moods}..remove(mood),
        modes: {..._filter.modes}..remove(mode),
        startDate: date ? null : _filter.startDate,
        endDate: date ? null : _filter.endDate,
      );
    });
  }

  Widget _activeFilter(String id, String label, VoidCallback remove) {
    final colors = SolaceColors.from(context);
    return ActionChip(
      key: ValueKey('journal-active-$id'),
      backgroundColor: colors.bannerFill,
      side: BorderSide(color: colors.bannerBorder),
      onPressed: remove,
      tooltip: 'Remove $label filter',
      label: Text(label, style: TextStyle(color: colors.bannerInk)),
      avatar: Icon(Icons.close_rounded, size: 17, color: colors.bannerInk),
    );
  }

  Future<void> _openFilter() async {
    final colors = SolaceColors.from(context);
    final next = await showModalBottomSheet<JournalFilter>(
      context: context,
      // Full height so the Drag handles swipe-down, but the sheet content
      // itself still sizes to fit what it holds.
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (_) => _FilterSheet(
        initial: _filter,
        sessions: sessionController.sessions
            .where((s) => matchesJournalQuery(s, _searchQuery))
            .toList(),
      ),
    );
    if (next != null && mounted) setState(() => _filter = next);
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    // The page colour itself, as Insights and You use. The gradient into the
    // surface colour is what made this page read whiter than its neighbours.
    return PopScope(
      // System back leaves selection mode first, and only then the page.
      canPop: widget.shellHandlesBack || !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!widget.shellHandlesBack && !didPop && _selecting) _exitSelection();
      },
      child: ColoredBox(
        color: colors.background,
        // No width cap and the same 22 px side inset as Today and Insights, so cards line up across the app's pages.
        child: AnimatedBuilder(
          animation: sessionController,
          builder: (context, _) {
            final all = sessionController.sessions;
            final hasSearch = _searchQuery.trim().isNotEmpty;
            final sessions = _visibleEntries(all);
            final groups = _groupSessions(sessions);
            if (_selecting && all.isEmpty) {
              // The list emptied out from under the selection: nothing left to select.
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _selecting) _exitSelection();
              });
            }
            final rangeText = _rangeLabel();
            // Preserve the field and selection controls during long list scrolls.
            Widget? compactHeader;
            return SafeArea(
              child: CustomScrollView(
                slivers: [
                  SliverLayoutBuilder(
                    builder: (context, constraints) {
                      final t = (constraints.scrollOffset / 72).clamp(0.0, 1.0);
                      if (t == 1 && compactHeader != null) {
                        return compactHeader!;
                      }
                      final header = PinnedHeaderSliver(
                        child: ColoredBox(
                          color: colors.background,
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              22,
                              22 - 16 * t,
                              22,
                              6,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _selecting
                                    ? _selectionHeader(sessions)
                                    : Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.center,
                                        children: [
                                          Expanded(
                                            child: Text(
                                              'Journal',
                                              style: TextStyle(
                                                fontSize: 29 - 10 * t,
                                                fontWeight: FontWeight.w800,
                                                letterSpacing: -0.5,
                                                color: colors.ink,
                                                height: 1.1,
                                              ),
                                            ),
                                          ),
                                          IconButton(
                                            key: const ValueKey(
                                              'journal-search',
                                            ),
                                            onPressed: _toggleSearch,
                                            tooltip: _searchOpen
                                                ? 'Close search'
                                                : 'Search entries',
                                            icon: Icon(
                                              _searchOpen
                                                  ? Icons.close_rounded
                                                  : Icons.search_rounded,
                                              size: 20,
                                            ),
                                            style: IconButton.styleFrom(
                                              minimumSize: const Size(40, 40),
                                              maximumSize: const Size(40, 40),
                                              backgroundColor:
                                                  (_searchOpen || hasSearch)
                                                  ? const Color(0x55FFB534)
                                                  : const Color(0xB8FFFFFF),
                                              foregroundColor: const Color(
                                                0xFF6C5E50,
                                              ),
                                              side: const BorderSide(
                                                color: Color(0x143B2F26),
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          IconButton(
                                            key: const ValueKey(
                                              'journal-filter',
                                            ),
                                            onPressed: _openFilter,
                                            tooltip: 'Filter entries',
                                            icon: Badge(
                                              isLabelVisible: _filter.isActive,
                                              smallSize: 9,
                                              backgroundColor: const Color(
                                                0xFFD9825B,
                                              ),
                                              child: const Icon(
                                                Icons.tune_rounded,
                                                size: 20,
                                              ),
                                            ),
                                            style: IconButton.styleFrom(
                                              minimumSize: const Size(40, 40),
                                              maximumSize: const Size(40, 40),
                                              backgroundColor: _filter.isActive
                                                  ? const Color(0x55FFB534)
                                                  : const Color(0xB8FFFFFF),
                                              foregroundColor: const Color(
                                                0xFF6C5E50,
                                              ),
                                              side: const BorderSide(
                                                color: Color(0x143B2F26),
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                if (!_selecting &&
                                    (_searchOpen || hasSearch)) ...[
                                  const SizedBox(height: 12),
                                  Container(
                                    decoration: BoxDecoration(
                                      color: colors.surface,
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(color: colors.border),
                                    ),
                                    child: TextField(
                                      key: const ValueKey(
                                        'journal-search-field',
                                      ),
                                      controller: _searchController,
                                      focusNode: _searchFocus,
                                      onChanged: (v) =>
                                          setState(() => _searchQuery = v),
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: _ink,
                                      ),
                                      decoration: InputDecoration(
                                        hintText:
                                            'Search entries & keywords...',
                                        hintStyle: const TextStyle(
                                          fontSize: 13.5,
                                          color: Color(0xFF9E8D74),
                                        ),
                                        prefixIcon: const Icon(
                                          Icons.search_rounded,
                                          size: 19,
                                          color: Color(0xFF8C7A60),
                                        ),
                                        suffixIcon: hasSearch
                                            ? IconButton(
                                                key: const ValueKey(
                                                  'journal-search-clear',
                                                ),
                                                onPressed: () {
                                                  _searchController.clear();
                                                  setState(
                                                    () => _searchQuery = '',
                                                  );
                                                },
                                                icon: const Icon(
                                                  Icons.close_rounded,
                                                  size: 18,
                                                  color: Color(0xFF8C7A60),
                                                ),
                                              )
                                            : null,
                                        border: InputBorder.none,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 12,
                                            ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      );
                      if (t == 1) compactHeader = header;
                      return header;
                    },
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (_filter.isActive || hasSearch) ...[
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${sessions.length} ${sessions.length == 1 ? 'entry' : 'entries'}',
                                    style: TextStyle(color: colors.mutedInk),
                                  ),
                                ),
                                TextButton(
                                  key: const ValueKey('journal-active-clear'),
                                  onPressed: _clearAllFilters,
                                  style: TextButton.styleFrom(
                                    foregroundColor: colors.bannerInk,
                                  ),
                                  child: const Text('Clear all'),
                                ),
                              ],
                            ),
                            if (_filter.isActive)
                              Wrap(
                                spacing: 8,
                                runSpacing: 2,
                                children: [
                                  for (final word in _filter.moods)
                                    _activeFilter(
                                      'mood-$word',
                                      word,
                                      () => _removeFilter(mood: word),
                                    ),
                                  for (final mode in _filter.modes)
                                    _activeFilter(
                                      'mode-${mode.name}',
                                      switch (mode) {
                                        CaptureMode.text => 'Text',
                                        CaptureMode.voice => 'Voice',
                                        CaptureMode.video => 'Video',
                                      },
                                      () => _removeFilter(mode: mode),
                                    ),
                                  if (rangeText != null)
                                    _activeFilter(
                                      'date',
                                      rangeText,
                                      () => _removeFilter(date: true),
                                    ),
                                ],
                              ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: _UnreadEntriesBanner(
                      sessionController: sessionController,
                    ),
                  ),
                  if (all.isEmpty)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: _EmptyJournal(),
                    )
                  else if (sessions.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _NothingMatches(onClear: _clearAllFilters),
                    )
                  else
                    SliverPadding(
                      // Room for the floating pill, which overlays the page.
                      padding: const EdgeInsets.fromLTRB(22, 14, 22, 120),
                      sliver: SliverList.builder(
                        itemCount: groups.length,
                        itemBuilder: (context, index) {
                          final group = groups[index];
                          return _JournalDayGroup(
                            date: group.date,
                            sessions: group.sessions,
                            searchQuery: _searchQuery,
                            selecting: _selecting,
                            selectedIds: _selectedIds,
                            onOpen: (session) => _onEntryTap(context, session),
                            onLongPress: _onEntryLongPress,
                          );
                        },
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  void _openSession(BuildContext context, SessionRecord session) {
    final profile = PersonalPatternProfile.from(
      sessions: sessionController.sessions,
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SessionDetailPage(
          session: session,
          personalization: profile,
          onDelete: (s) => sessionController.deleteSession(s.id),
          onReanalyze: sessionController.reanalyze,
          onReview: sessionController.reviewReading,
          onChatAbout: widget.onChatAbout == null
              ? null
              : (s) {
                  Navigator.of(context).pop();
                  widget.onChatAbout!(s);
                },
          existingChat: widget.latestChatForSession?.call(session.id),
          onContinueChat: widget.onContinueChat == null
              ? null
              : (conversationId) {
                  Navigator.of(context).pop();
                  widget.onContinueChat!(conversationId);
                },
        ),
      ),
    );
  }
}

class _NothingMatches extends StatelessWidget {
  const _NothingMatches({required this.onClear});

  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Center(
      key: const ValueKey('journal-nothing-matches'),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'No entries match your search or filter.',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: JournalPage._ink,
              ),
            ),
            const SizedBox(height: 6),
            TextButton(
              key: const ValueKey('journal-clear-filter'),
              onPressed: onClear,
              child: const Text('Show everything'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Pick moods and/or kinds of entry. Counts beside each word are of ALL entries, so the person can see
/// what a filter would find before choosing it.
class _FilterSheet extends StatefulWidget {
  const _FilterSheet({required this.initial, required this.sessions});

  final JournalFilter initial;
  final List<SessionRecord> sessions;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late Set<String> _moods = {...widget.initial.moods};
  late Set<CaptureMode> _modes = {...widget.initial.modes};
  late DateTime? _startDate = widget.initial.startDate;
  late DateTime? _endDate = widget.initial.endDate;

  DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  bool _sameDay(DateTime? a, DateTime? b) =>
      a != null &&
      b != null &&
      a.year == b.year &&
      a.month == b.month &&
      a.day == b.day;

  String _formatDate(DateTime d) {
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
    return '${months[d.month - 1]} ${d.day}, ${d.year}';
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final today = _dateOnly(now);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: today.add(const Duration(days: 1)),
      initialDateRange: (_startDate != null && _endDate != null)
          ? DateTimeRange(start: _startDate!, end: _endDate!)
          : null,
      helpText: 'Select journal time range',
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context).colorScheme.copyWith(
            primary: const Color(0xFFB26E0F),
            onPrimary: Colors.white,
            surface: const Color(0xFFFFFDF6),
            onSurface: const Color(0xFF3A3125),
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _startDate = _dateOnly(picked.start);
        _endDate = _dateOnly(picked.end);
      });
    }
  }

  Future<void> _pickSingleDate({required bool isStart}) async {
    final now = _dateOnly(DateTime.now());
    final initial = isStart
        ? (_startDate ?? _endDate ?? now)
        : (_endDate ?? _startDate ?? now);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(now) ? now : initial,
      firstDate: DateTime(2020),
      lastDate: now.add(const Duration(days: 1)),
      helpText: isStart ? 'Start date' : 'End date',
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context).colorScheme.copyWith(
            primary: const Color(0xFFB26E0F),
            onPrimary: Colors.white,
            surface: const Color(0xFFFFFDF6),
            onSurface: const Color(0xFF3A3125),
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null && mounted) {
      final d = _dateOnly(picked);
      setState(() {
        if (isStart) {
          _startDate = d;
          if (_endDate != null && _endDate!.isBefore(d)) _endDate = d;
        } else {
          _endDate = d;
          if (_startDate != null && _startDate!.isAfter(d)) _startDate = d;
        }
      });
    }
  }

  int _countMood(String word) => widget.sessions.where((s) {
    final m = s.effectiveMood;
    return (s.isPrivate
            ? JournalFilter.privateLabel
            : m == null
            ? JournalFilter.notRead
            : Moods.display(m)) ==
        word;
  }).length;

  int _countMode(CaptureMode mode) =>
      widget.sessions.where((s) => s.mode == mode).length;

  Widget _chip({
    required Key key,
    required String label,
    required int count,
    required bool selected,
    required VoidCallback onTap,
    Color? dot,
  }) {
    return FilterChip(
      key: key,
      selected: selected,
      showCheckmark: false,
      onSelected: (_) => onTap(),
      avatar: dot == null
          ? null
          : Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
      label: Text('$label · $count'),
      backgroundColor: const Color(0xFFFFF8E8),
      selectedColor: const Color(0xFFFFE2B0),
      side: BorderSide(
        color: selected ? const Color(0xFFD9A441) : const Color(0x66D6AA50),
      ),
      labelStyle: const TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
        color: Color(0xFF3A3125),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const heading = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w800,
      letterSpacing: 1.1,
      color: Color(0xFF9C8B72),
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
        child: Column(
          key: const ValueKey('journal-filter-sheet'),
          // The sheet's height is whatever the content needs — never a layout
          // fight between a scroll view and full-height constraints.
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Filter your journal',
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w800,
                color: Color(0xFF3A3125),
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'How each entry read, not a label you chose.',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF8A7A61),
              ),
            ),
            const SizedBox(height: 16),
            const Text('HOW IT READ', style: heading),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final word in [
                  ...JournalFilter.moodWords,
                  JournalFilter.notRead,
                  JournalFilter.privateLabel,
                ])
                  _chip(
                    key: ValueKey('filter-mood-$word'),
                    label: word,
                    count: _countMood(word),
                    selected: _moods.contains(word),
                    dot:
                        word == JournalFilter.privateLabel ||
                            word == JournalFilter.notRead
                        ? null
                        : moodColors[Moods.values.firstWhere(
                            (m) => Moods.display(m) == word,
                          )],
                    onTap: () => setState(
                      () => _moods.contains(word)
                          ? _moods.remove(word)
                          : _moods.add(word),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            const Text('KIND OF ENTRY', style: heading),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final (mode, label) in [
                  (CaptureMode.text, 'Text'),
                  (CaptureMode.voice, 'Voice'),
                  (CaptureMode.video, 'Video'),
                ])
                  _chip(
                    key: ValueKey('filter-mode-${mode.name}'),
                    label: label,
                    count: _countMode(mode),
                    selected: _modes.contains(mode),
                    onTap: () => setState(
                      () => _modes.contains(mode)
                          ? _modes.remove(mode)
                          : _modes.add(mode),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            const Text('TIME RANGE', style: heading),
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final today = _dateOnly(DateTime.now());
                final last7Start = today.subtract(const Duration(days: 6));
                final last30Start = today.subtract(const Duration(days: 29));
                final isAll = _startDate == null && _endDate == null;
                final isToday =
                    _sameDay(_startDate, today) && _sameDay(_endDate, today);
                final is7d =
                    _sameDay(_startDate, last7Start) &&
                    _sameDay(_endDate, today);
                final is30d =
                    _sameDay(_startDate, last30Start) &&
                    _sameDay(_endDate, today);
                final isCustom = !isAll && !isToday && !is7d && !is30d;

                Widget rangeChip({
                  required Key key,
                  required String label,
                  required bool selected,
                  required VoidCallback onTap,
                }) {
                  return FilterChip(
                    key: key,
                    selected: selected,
                    showCheckmark: false,
                    onSelected: (_) => onTap(),
                    label: Text(label),
                    backgroundColor: const Color(0xFFFFF8E8),
                    selectedColor: const Color(0xFFFFE2B0),
                    side: BorderSide(
                      color: selected
                          ? const Color(0xFFD9A441)
                          : const Color(0x66D6AA50),
                    ),
                    labelStyle: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF3A3125),
                    ),
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        rangeChip(
                          key: const ValueKey('filter-range-all'),
                          label: 'All time',
                          selected: isAll,
                          onTap: () => setState(() {
                            _startDate = null;
                            _endDate = null;
                          }),
                        ),
                        rangeChip(
                          key: const ValueKey('filter-range-today'),
                          label: 'Today',
                          selected: isToday,
                          onTap: () => setState(() {
                            _startDate = today;
                            _endDate = today;
                          }),
                        ),
                        rangeChip(
                          key: const ValueKey('filter-range-7d'),
                          label: 'Last 7 days',
                          selected: is7d,
                          onTap: () => setState(() {
                            _startDate = last7Start;
                            _endDate = today;
                          }),
                        ),
                        rangeChip(
                          key: const ValueKey('filter-range-30d'),
                          label: 'Last 30 days',
                          selected: is30d,
                          onTap: () => setState(() {
                            _startDate = last30Start;
                            _endDate = today;
                          }),
                        ),
                        rangeChip(
                          key: const ValueKey('filter-range-custom'),
                          label: 'Pick range…',
                          selected: isCustom,
                          onTap: _pickDateRange,
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('filter-date-from'),
                            onPressed: () => _pickSingleDate(isStart: true),
                            icon: const Icon(
                              Icons.calendar_today_rounded,
                              size: 15,
                            ),
                            label: Text(
                              _startDate == null
                                  ? 'From: Any'
                                  : 'From: ${_formatDate(_startDate!)}',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFF3A3125),
                              side: const BorderSide(color: Color(0x66D6AA50)),
                              backgroundColor: const Color(0xFFFFF8E8),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 10,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('filter-date-to'),
                            onPressed: () => _pickSingleDate(isStart: false),
                            icon: const Icon(Icons.event_rounded, size: 15),
                            label: Text(
                              _endDate == null
                                  ? 'To: Any'
                                  : 'To: ${_formatDate(_endDate!)}',
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFF3A3125),
                              side: const BorderSide(color: Color(0x66D6AA50)),
                              backgroundColor: const Color(0xFFFFF8E8),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 10,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 18),
            Builder(
              builder: (context) {
                final draft = JournalFilter(
                  moods: _moods,
                  modes: _modes,
                  startDate: _startDate,
                  endDate: _endDate,
                );
                final matchCount = widget.sessions.where(draft.matches).length;
                return Row(
                  children: [
                    TextButton(
                      key: const ValueKey('filter-reset'),
                      onPressed: () => setState(() {
                        _moods = {};
                        _modes = {};
                        _startDate = null;
                        _endDate = null;
                      }),
                      child: const Text('Reset'),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        key: const ValueKey('filter-apply'),
                        onPressed: () => Navigator.of(context).pop(draft),
                        child: Text(
                          'Show $matchCount ${matchCount == 1 ? 'entry' : 'entries'}',
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyJournal extends StatelessWidget {
  const _EmptyJournal();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.auto_stories_outlined,
              size: 40,
              color: Color(0xFFB26E0F),
            ),
            const SizedBox(height: 18),
            const Text(
              'A blank page is a beginning.',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: JournalPage._ink,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Check-ins and reflections gather here.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF7B6A55),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _JournalDayGroup extends StatelessWidget {
  const _JournalDayGroup({
    required this.date,
    required this.sessions,
    required this.onOpen,
    this.onLongPress,
    this.searchQuery = '',
    this.selecting = false,
    this.selectedIds = const {},
  });

  final DateTime date;
  final List<SessionRecord> sessions;
  final ValueChanged<SessionRecord> onOpen;
  final ValueChanged<SessionRecord>? onLongPress;
  final String searchQuery;
  final bool selecting;
  final Set<String> selectedIds;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(width: 11),
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(
                  color: Color(0xFFD9BE7F),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 12),
              Text(
                _dateLabel(context, date),
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF3A3125),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (var index = 0; index < sessions.length; index++)
            _StitchedEntry(
              session: sessions[index],
              isLast: index == sessions.length - 1,
              searchQuery: searchQuery,
              selecting: selecting,
              selected: selectedIds.contains(sessions[index].id),
              onTap: () => onOpen(sessions[index]),
              onLongPress: onLongPress == null
                  ? null
                  : () => onLongPress!(sessions[index]),
            ),
        ],
      ),
    );
  }

  String _dateLabel(BuildContext context, DateTime value) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final dateOnly = DateTime(value.year, value.month, value.day);
    if (dateOnly == today) return 'Today';
    if (dateOnly == today.subtract(const Duration(days: 1))) return 'Yesterday';
    const weekdays = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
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
    return '${weekdays[value.weekday - 1]}, ${months[value.month - 1]} ${value.day}';
  }
}

class _StitchedEntry extends StatelessWidget {
  const _StitchedEntry({
    required this.session,
    required this.isLast,
    required this.onTap,
    this.onLongPress,
    this.searchQuery = '',
    this.selecting = false,
    this.selected = false,
  });

  final SessionRecord session;
  final bool isLast;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String searchQuery;
  final bool selecting;
  final bool selected;

  static const _calm = Color(0xFF8FB083);

  @override
  Widget build(BuildContext context) {
    final beadColor = _beadColor();
    final modeLabel = switch (session.mode) {
      CaptureMode.text => 'TEXT CHECK-IN',
      CaptureMode.voice => 'VOICE CHECK-IN',
      CaptureMode.video => 'VIDEO CHECK-IN',
    };
    final time = MaterialLocalizations.of(
      context,
    ).formatTimeOfDay(TimeOfDay.fromDateTime(session.createdAt));
    final snippet = session.text?.trim().isNotEmpty == true
        ? session.text!.trim()
        : session.awaitingRecording
        ? 'Waiting to be written down. Safe on this phone.'
        : session.effectiveMood != null
        ? 'It read as ${Moods.display(session.effectiveMood).toLowerCase()}.'
        : 'A gentle check-in, kept here.';

    return Semantics(
      // Announced as selected only while the journal is in selection mode.
      selected: selecting ? selected : null,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 32,
              child: Stack(
                alignment: Alignment.topCenter,
                children: [
                  if (!isLast)
                    Positioned(
                      top: 0,
                      bottom: 0,
                      child: CustomPaint(
                        painter: _DashedThreadPainter(
                          color: const Color(0xFFE7D4A4),
                        ),
                      ),
                    ),
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: beadColor,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: const Color(
                            0xFF96641E,
                          ).withValues(alpha: 0.25),
                          blurRadius: 8,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Icon(
                      _modeIcon(session.mode),
                      size: 14,
                      color: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 14),
                // The shadow lives on a plain box outside the Material: painted by
                // an Ink inside it, the shadow was clipped to a rectangle and
                // showed as a square haze behind the rounded corners.
                child: Container(
                  decoration: BoxDecoration(
                    color: selecting && selected
                        ? const Color(0xFFFBEBC2)
                        : const Color(0xFFFFFDF6),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                      color: selecting && selected
                          ? const Color(0xFFD9A441)
                          : const Color(0x60E2C185),
                      width: selecting && selected ? 1.5 : 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0x3396641E),
                        blurRadius: 22,
                        offset: const Offset(0, 10),
                      ),
                      BoxShadow(
                        color: const Color(0x1F96641E),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(22),
                      onTap: onTap,
                      onLongPress: onLongPress,
                      child: Ink(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(15, 15, 12, 14),
                          child: Stack(
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          modeLabel,
                                          style: const TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w800,
                                            letterSpacing: 1.3,
                                            color: Color(0xFFAC9770),
                                          ),
                                        ),
                                      ),
                                      Text(
                                        time,
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: Color(0xFF8A7458),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 7),
                                  HighlightedText(
                                    journalSearchSnippet(snippet, searchQuery),
                                    query: searchQuery,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF483523),
                                      height: 1.35,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      if (session.isPrivate ||
                                          session.effectiveMood != null)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: beadColor.withValues(
                                              alpha: 0.16,
                                            ),
                                            borderRadius: BorderRadius.circular(
                                              99,
                                            ),
                                          ),
                                          child: Text(
                                            session.isPrivate
                                                ? 'Private'
                                                : Moods.display(
                                                    session.effectiveMood,
                                                  ),
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w800,
                                              color: _moodInk(beadColor),
                                            ),
                                          ),
                                        ),
                                      const Spacer(),
                                      if (selecting)
                                        Icon(
                                          selected
                                              ? Icons.check_circle_rounded
                                              : Icons
                                                    .radio_button_unchecked_rounded,
                                          size: 20,
                                          color: selected
                                              ? const Color(0xFFB26E0F)
                                              : const Color(0xFFC6B28C),
                                        )
                                      else
                                        const Icon(
                                          Icons.chevron_right_rounded,
                                          size: 20,
                                          color: Color(0xFFC6B28C),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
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

  /// The bead takes the colour of how the entry READ (the model's mood), the same colours as the mood
  /// strip in Insights. Older entries use the word that was picked at the time; with neither, a neutral bead.
  Color _beadColor() {
    final mood = session.effectiveMood;
    return (mood == null ? null : moodColors[mood]) ?? _calm;
  }

  Color _moodInk(Color bead) =>
      HSLColor.fromColor(bead).withLightness(0.30).toColor();

  IconData _modeIcon(CaptureMode mode) {
    return switch (mode) {
      CaptureMode.text => Icons.edit_outlined,
      CaptureMode.voice => Icons.graphic_eq_rounded,
      CaptureMode.video => Icons.videocam_outlined,
    };
  }
}

class _DashedThreadPainter extends CustomPainter {
  const _DashedThreadPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    const dash = 6.0;
    const gap = 5.0;
    final x = size.width / 2;
    for (double y = 0; y < size.height; y += dash + gap) {
      final end = y + dash < size.height ? y + dash : size.height;
      canvas.drawLine(Offset(x, y), Offset(x, end), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _DashedThreadPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _SessionDayGroup {
  const _SessionDayGroup({required this.date, required this.sessions});

  final DateTime date;
  final List<SessionRecord> sessions;
}

List<_SessionDayGroup> _groupSessions(List<SessionRecord> sessions) {
  final groups = <String, List<SessionRecord>>{};
  final dates = <String, DateTime>{};
  for (final session in sessions) {
    final date = DateTime(
      session.createdAt.year,
      session.createdAt.month,
      session.createdAt.day,
    );
    final key = date.toIso8601String();
    groups.putIfAbsent(key, () => []).add(session);
    dates[key] = date;
  }

  final keys = groups.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final key in keys)
      _SessionDayGroup(
        date: dates[key]!,
        // Within a day the entries read in the order they were made: the newest sits at the bottom.
        sessions: List.unmodifiable(
          groups[key]!..sort((a, b) => a.createdAt.compareTo(b.createdAt)),
        ),
      ),
  ];
}

/// Offers to read earlier entries that have no emotion reading yet (made before readings existed, or
/// without local models). Asks for the person's OK first, then reads them one by one and says how many.
class _UnreadEntriesBanner extends StatefulWidget {
  const _UnreadEntriesBanner({required this.sessionController});

  final SessionController sessionController;

  @override
  State<_UnreadEntriesBanner> createState() => _UnreadEntriesBannerState();
}

class _UnreadEntriesBannerState extends State<_UnreadEntriesBanner> {
  bool _busy = false;

  Future<void> _read() async {
    final consent = CheckInModePage.consent;
    if (consent != null && !await askEmotionConsent(context, consent)) return;
    if (!mounted) return;
    setState(() => _busy = true);
    final total = widget.sessionController.unread.length;
    final read = await widget.sessionController.reanalyzeUnread();
    final why = read == 0
        ? await explainNoReading()
        : null; // what is actually in the way, not a guess
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            read == total
                ? 'Read $read earlier ${read == 1 ? 'entry' : 'entries'}.'
                : read == 0
                ? why!
                : 'Read $read of $total. The remaining entries can be retried later.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.sessionController.unread.length;
    if (count == 0) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('unread-banner'),
      margin: const EdgeInsets.fromLTRB(22, 12, 22, 0),
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF6E2),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFF6E4C8)),
      ),
      child: Row(
        children: [
          const IconTile(
            icon: Icons.auto_awesome_outlined,
            color: kitAmber,
            size: 38,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$count earlier ${count == 1 ? 'entry is' : 'entries are'} not read yet',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF3A3125),
                  ),
                ),
                const Text(
                  'Read them to see how each felt.',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF8A7A61),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            key: const ValueKey('read-earlier'),
            onPressed: _busy ? null : _read,
            child: Text(_busy ? 'Reading…' : 'Read now'),
          ),
        ],
      ),
    );
  }
}
