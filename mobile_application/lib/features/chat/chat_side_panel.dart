import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/models/chat_conversation_record.dart';
import '../../core/theme/solace_palette.dart';
import '../../domain/chat/conversation_search.dart';
import 'chat_controller.dart';
import 'conversation_history.dart';
import 'highlighted_text.dart';

/// Right-hand ChatGPT/Claude-inspired side panel for ChatPage:
/// pinned top search + new-chat CTA, full-height scrollable conversation list
/// (so filtering never shrinks under the mobile keyboard), and pinned bottom
/// conversation tools (emotional breakdown and companion server status).
class ChatSidePanel extends StatefulWidget {
  const ChatSidePanel({
    required this.chatController,
    required this.isServerConnected,
    required this.isServerConnecting,
    required this.onSelectThread,
    required this.onNewConversation,
    required this.onOpenBreakdown,
    required this.onOpenServerSettings,
    this.activeThreadId,
    this.lastLatencyMs,
    this.onDeleteThread,
    super.key,
  });

  final ChatController chatController;
  final String? activeThreadId;
  final bool isServerConnected;
  final bool isServerConnecting;
  final int? lastLatencyMs;
  final ValueChanged<ConversationThread> onSelectThread;
  final VoidCallback onNewConversation;
  final VoidCallback onOpenBreakdown;
  final VoidCallback onOpenServerSettings;
  final ValueChanged<String>? onDeleteThread;

  @override
  State<ChatSidePanel> createState() => _ChatSidePanelState();
}

class _ChatSidePanelState extends State<ChatSidePanel> {
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    final initial = widget.chatController.highlightQuery;
    if (initial != null && initial.isNotEmpty) {
      _query = initial;
      _searchController.text = initial;
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _setQuery(String value) {
    setState(() => _query = value);
  }

  @override
  Widget build(BuildContext context) {
    final colors = SolaceColors.from(context);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final drawerWidth = math.min(screenWidth * 0.86, 344.0);

    return Drawer(
      key: const ValueKey('chat-side-panel'),
      width: drawerWidth,
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.horizontal(left: Radius.circular(28)),
      ),
      child: SafeArea(
        bottom: false,
        child: ListenableBuilder(
          listenable: widget.chatController,
          builder: (context, _) {
            final records = [
              for (final r in widget.chatController.conversations)
                if (r.isPersistent) r,
            ];
            final hasQuery = _query.trim().isNotEmpty;
            final visible =
                <
                  ({
                    ChatConversationRecord record,
                    ConversationThread thread,
                    ConversationSearchMatch? match,
                  })
                >[];

            for (final r in records) {
              final thread = ConversationThread.fromRecord(
                r,
                isActive: r.id == widget.activeThreadId,
              );
              if (!hasQuery) {
                visible.add((record: r, thread: thread, match: null));
              } else {
                final hit = matchConversationRecord(r, _query);
                if (hit != null) {
                  visible.add((record: r, thread: thread, match: hit));
                }
              }
            }

            final now = DateTime.now();
            String group(int i) {
              if (hasQuery) return 'Search results';
              final date = visible[i].record.updatedAt.toLocal();
              if (DateUtils.isSameDay(now, date)) return 'Today';
              if (DateUtils.isSameDay(
                DateTime(now.year, now.month, now.day - 1),
                date,
              )) {
                return 'Yesterday';
              }
              final monday = DateTime(
                now.year,
                now.month,
                now.day - now.weekday + 1,
              );
              if (!date.isBefore(monday)) return 'Earlier this week';
              return MaterialLocalizations.of(context).formatMonthYear(date);
            }

            final status = widget.isServerConnected
                ? 'Connected${widget.lastLatencyMs == null ? '' : ' · ${widget.lastLatencyMs} ms'}'
                : widget.isServerConnecting
                ? 'Connecting'
                : 'Offline';
            void open(VoidCallback action) {
              Navigator.of(context).pop();
              action();
            }

            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 6, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Conversations',
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            color: colors.ink,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('side-panel-new-chat'),
                        tooltip: 'New conversation',
                        onPressed: () => open(widget.onNewConversation),
                        icon: const Icon(Icons.edit_square),
                      ),
                      IconButton(
                        key: const ValueKey('side-panel-close'),
                        tooltip: 'Close panel',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: TextField(
                    key: const ValueKey('history-search-field'),
                    controller: _searchController,
                    onChanged: _setQuery,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Search chats',
                      filled: true,
                      fillColor: colors.chipSurface,
                      border: OutlineInputBorder(
                        borderSide: BorderSide.none,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              key: const ValueKey('history-search-clear'),
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () {
                                _searchController.clear();
                                _setQuery('');
                                widget.chatController.setHighlightQuery(null);
                              },
                            ),
                    ),
                  ),
                ),
                Expanded(
                  child: visible.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Text(
                              hasQuery
                                  ? 'No matching conversations.'
                                  : 'Your past conversations with Sol will appear here.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: colors.mutedInk),
                            ),
                          ),
                        )
                      : ListView.builder(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.fromLTRB(10, 4, 6, 12),
                          itemCount: visible.length,
                          itemBuilder: (context, index) {
                            final entry = visible[index];
                            final thread = entry.thread;
                            final snippet = entry.match?.matchedExcerpt;
                            final heading = group(index);
                            void select() {
                              widget.chatController.setHighlightQuery(
                                hasQuery ? _query : null,
                              );
                              open(() => widget.onSelectThread(thread));
                            }

                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (index == 0 || heading != group(index - 1))
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      16,
                                      0,
                                      4,
                                    ),
                                    child: Semantics(
                                      header: true,
                                      child: Text(
                                        heading,
                                        style: TextStyle(
                                          color: colors.mutedInk,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ),
                                Row(
                                  children: [
                                    SizedBox(
                                      width: 10,
                                      child: thread.isActive
                                          ? Align(
                                              alignment: Alignment.centerLeft,
                                              child: Container(
                                                width: 3,
                                                height: 18,
                                                color: colors.amber,
                                              ),
                                            )
                                          : null,
                                    ),
                                    Expanded(
                                      child: Semantics(
                                        selected: thread.isActive,
                                        button: true,
                                        child: InkWell(
                                          key: ValueKey(
                                            'history-thread-${thread.id}',
                                          ),
                                          onTap: select,
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              minHeight: 48,
                                            ),
                                            child: Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    vertical: 10,
                                                  ),
                                              child: Column(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  HighlightedText(
                                                    thread.title,
                                                    query: _query,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 16,
                                                      color: colors.ink,
                                                      fontWeight:
                                                          thread.isActive
                                                          ? FontWeight.w800
                                                          : FontWeight.w500,
                                                    ),
                                                  ),
                                                  if (snippet != null)
                                                    HighlightedText(
                                                      snippet,
                                                      query: _query,
                                                      maxLines: 2,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        color: colors.mutedInk,
                                                        fontSize: 13,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      key: ValueKey(
                                        'history-options-${thread.id}',
                                      ),
                                      tooltip: 'Options for ${thread.title}',
                                      icon: Icon(
                                        Icons.more_horiz_rounded,
                                        color: colors.mutedInk,
                                      ),
                                      onPressed: () => _options(thread, select),
                                    ),
                                  ],
                                ),
                              ],
                            );
                          },
                        ),
                ),
                Divider(height: 1, color: colors.border),
                SafeArea(
                  top: false,
                  minimum: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextButton.icon(
                          key: const ValueKey('chat-breakdown'),
                          onPressed: () => open(widget.onOpenBreakdown),
                          icon: const Icon(Icons.waves_rounded, size: 20),
                          label: const Text(
                            'Breakdown',
                            semanticsLabel: 'Emotional breakdown',
                          ),
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            foregroundColor: colors.ink,
                          ),
                        ),
                      ),
                      Container(height: 24, width: 1, color: colors.border),
                      Expanded(
                        child: Tooltip(
                          message: 'Companion server · $status',
                          child: TextButton.icon(
                            key: const ValueKey('chat-server-settings'),
                            onPressed: () => open(widget.onOpenServerSettings),
                            icon: Icon(
                              widget.isServerConnected
                                  ? Icons.sensors_rounded
                                  : widget.isServerConnecting
                                  ? Icons.sync
                                  : Icons.sensors_off_rounded,
                              size: 20,
                              color: widget.isServerConnected
                                  ? const Color(0xff307060)
                                  : colors.mutedInk,
                            ),
                            label: Text(
                              !widget.isServerConnected &&
                                      !widget.isServerConnecting
                                  ? 'Offline'
                                  : 'Server',
                            ),
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              foregroundColor: colors.ink,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _options(ConversationThread thread, VoidCallback select) async {
    FocusScope.of(context).unfocus();
    final action = await showModalBottomSheet<_ThreadAction>(
      context: context,
      showDragHandle: true,
      backgroundColor: SolaceColors.from(context).surface,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(thread.title),
                subtitle: Text(
                  '${thread.dateStr} · ${thread.messageCount} ${thread.messageCount == 1 ? 'message' : 'messages'}',
                ),
              ),
              ListTile(
                title: const Text('Open chat'),
                onTap: () => Navigator.pop(ctx, _ThreadAction.open),
              ),
              if (widget.onDeleteThread != null)
                ListTile(
                  title: const Text('Delete conversation'),
                  textColor: const Color(0xffa3382d),
                  onTap: () => Navigator.pop(ctx, _ThreadAction.delete),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == _ThreadAction.open) {
      select();
    } else if (await confirmConversationDeletion(context, thread) && mounted) {
      widget.onDeleteThread?.call(thread.id);
    }
  }
}

enum _ThreadAction { open, delete }
