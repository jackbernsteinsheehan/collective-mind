import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../main.dart';
import '../rounds.dart';
import '../theme.dart';
import '../widgets.dart';

enum _SendState { sending, failed }

class DebateScreen extends StatefulWidget {
  const DebateScreen({super.key, required this.debateId});
  final String debateId;

  @override
  State<DebateScreen> createState() => _DebateScreenState();
}

class _DebateScreenState extends State<DebateScreen> {
  final _composer = TextEditingController();
  final _scroll = ScrollController();
  final _me = supabase.auth.currentUser!.id;
  RealtimeChannel? _channel;

  Map<String, dynamic>? _debate;
  List<Map<String, dynamic>> _turns = [];
  List<Map<String, dynamic>> _scores = [];
  String? _loadError;

  // The turn being sent, shown immediately and marked sent/failed when submit-turn responds.
  String? _pendingId;
  String? _pendingText;
  _SendState? _pendingState;
  String? _sendError;

  @override
  void initState() {
    super.initState();
    _load();
    // Opponent turns stay hidden by RLS until their step advances, and a step
    // advancing is a debates UPDATE, so reload on either table changing.
    _channel = supabase
        .channel('debate:${widget.debateId}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'turns',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'debate_id', value: widget.debateId),
          callback: (_) => _load(),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'debates',
          filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'id', value: widget.debateId),
          callback: (_) => _load(),
        )
        .subscribe();
  }

  @override
  void dispose() {
    if (_channel != null) supabase.removeChannel(_channel!);
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final debate = await supabase
          .from('debates')
          .select('id, status, current_round, deadline, user_a, user_b, issues(statement), '
              'a:profiles!debates_user_a_fkey(handle), b:profiles!debates_user_b_fkey(handle)')
          .eq('id', widget.debateId)
          .single();
      final turns = await supabase
          .from('turns')
          .select('id, user_id, round, body, submitted_at')
          .eq('debate_id', widget.debateId)
          .order('round')
          .order('submitted_at');
      final scores = debate['status'] == 'scored'
          ? await supabase.from('scores').select().eq('debate_id', widget.debateId)
          : <Map<String, dynamic>>[];
      if (!mounted) return;
      final firstLoad = _debate == null;
      final newContent = turns.length > _turns.length || scores.length > _scores.length;
      setState(() {
        _debate = debate;
        _turns = List<Map<String, dynamic>>.from(turns);
        _scores = List<Map<String, dynamic>>.from(scores);
        _loadError = null;
        if (_pendingId != null && _turns.any((t) => t['id'] == _pendingId)) _clearPending();
      });
      if (firstLoad) {
        _scrollToBottom(animate: false);
      } else if (newContent) {
        _scrollToBottom();
      }
    } on PostgrestException catch (e) {
      if (mounted) setState(() => _loadError = e.message);
    }
  }

  /// Jumps to the newest turn (or results) once the frame with it has been laid out.
  void _scrollToBottom({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = _scroll.position.maxScrollExtent;
      if (animate) {
        _scroll.animateTo(target, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  void _clearPending() {
    _pendingId = null;
    _pendingText = null;
    _pendingState = null;
  }

  Future<void> _submit({bool retry = false}) async {
    final text = retry ? _pendingText! : _composer.text.trim();
    if (text.isEmpty) return;
    setState(() {
      // Reuse the id on retry so a request that actually succeeded isn't posted twice.
      _pendingId = retry ? _pendingId : const Uuid().v4();
      _pendingText = text;
      _pendingState = _SendState.sending;
      _sendError = null;
    });
    if (!retry) _composer.clear();
    _scrollToBottom();

    try {
      await supabase.functions.invoke('submit-turn', body: {
        'turn_id': _pendingId,
        'debate_id': widget.debateId,
        'text': text,
      });
      await _load();
      if (mounted) setState(_clearPending);
    } on FunctionException catch (e) {
      final details = e.details;
      final message = details is Map && details['error'] is String ? details['error'] as String : 'Couldn\'t send your turn. Try again.';
      final blocked = details is Map && details['blocked'] == true;
      if (!mounted) return;
      setState(() {
        _sendError = message;
        if (blocked || e.status == 400 || e.status == 422) {
          // Not retryable as-is: put the text back so they can edit it.
          _composer.text = text;
          _clearPending();
        } else {
          _pendingState = _SendState.failed;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _sendError = 'You seem to be offline. Your turn is saved here, so retry when you\'re back.';
          _pendingState = _SendState.failed;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _debate;
    if (_loadError != null) {
      return Scaffold(
        appBar: AppBar(),
        body: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Couldn\'t load this debate',
          message: _loadError!,
          action: OutlinedButton(onPressed: _load, child: const Text('Try again')),
        ),
      );
    }
    if (d == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));

    final theme = Theme.of(context);
    final iAmA = d['user_a'] == _me;
    final opponent = (iAmA ? d['b'] : d['a'])['handle'] as String;
    final current = d['current_round'] as int;
    final status = d['status'] as String;
    final active = status == 'active';
    final submittedThisRound = _turns.any((t) => t['user_id'] == _me && t['round'] == current);
    final myTurn = active && rounds[current].isMyTurn(iAmA: iAmA) && !submittedThisRound;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('vs $opponent'),
            Text(
              active ? 'Step ${current + 1} of ${rounds.length} · ${rounds[current].label}' : _statusLine(status),
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        bottom: active
            ? PreferredSize(
                preferredSize: const Size.fromHeight(3),
                child: LinearProgressIndicator(
                  value: current / rounds.length,
                  minHeight: 3,
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                ),
              )
            : null,
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                _topicCard(d['issues']['statement'] as String, iAmA),
                for (var r = 0; r < rounds.length && r <= current; r++)
                  ..._roundSection(r, iAmA: iAmA, opponent: opponent, showEmpty: r == current && _pendingText != null),
                if (_pendingText != null) _turnBubble(_pendingText!, author: 'You', mine: true, state: _pendingState),
                if (status == 'scored') _results(opponent),
              ],
            ),
          ),
          _bottomPanel(
            status: status,
            current: current,
            myTurn: myTurn,
            submittedThisRound: submittedThisRound,
            opponent: opponent,
          ),
        ],
      ),
    );
  }

  String _statusLine(String status) {
    switch (status) {
      case 'awaiting_score':
      case 'scoring':
        return 'Finished · being scored';
      case 'scored':
        return 'Finished · results are in';
      case 'forfeited':
        return 'Forfeited';
      default:
        return 'Finished';
    }
  }

  Widget _topicCard(String statement, bool iAmA) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Overline('The statement'),
            const SizedBox(height: 8),
            Text(statement, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 12),
            SideChip(isFor: iAmA, prefix: 'You\'re arguing '),
          ],
        ),
      ),
    );
  }

  List<Widget> _roundSection(int r, {required bool iAmA, required String opponent, required bool showEmpty}) {
    final turns = _turns.where((t) => t['round'] == r).toList()
      ..sort((x, y) => (x['user_id'] == _me ? 0 : 1).compareTo(y['user_id'] == _me ? 0 : 1));
    if (turns.isEmpty && !showEmpty) return const [];
    final round = rounds[r];
    // Single-speaker steps say whose they are; "both" steps show both turns under one heading.
    final heading = round.who == Actor.both
        ? round.label
        : '${round.isMyTurn(iAmA: iAmA) ? 'Your' : '$opponent\'s'} ${round.label.toLowerCase()}';
    return [
      Padding(padding: const EdgeInsets.fromLTRB(4, 24, 4, 8), child: Overline(heading)),
      for (final t in turns)
        _turnBubble(
          t['body'] as String,
          author: t['user_id'] == _me ? 'You' : opponent,
          mine: t['user_id'] == _me,
          isFor: (t['user_id'] == _debate!['user_a']),
        ),
    ];
  }

  Widget _turnBubble(String body, {required String author, required bool mine, bool? isFor, _SendState? state}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final side = sideColor(isFor: isFor ?? (_debate!['user_a'] == _me));
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            color: mine ? scheme.primaryContainer.withValues(alpha: 0.6) : scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
            border: Border(left: BorderSide(color: side, width: 3)),
          ),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(author, style: theme.textTheme.labelMedium?.copyWith(color: side, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              SelectableText(body, style: theme.textTheme.bodyLarge?.copyWith(height: 1.4)),
              if (state == _SendState.sending) ...[
                const SizedBox(height: 8),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 8),
                  Text('Checking and sending…', style: theme.textTheme.bodySmall),
                ]),
              ],
              if (state == _SendState.failed) ...[
                const SizedBox(height: 4),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.error_outline, size: 16, color: scheme.error),
                  const SizedBox(width: 4),
                  Text('Didn\'t send', style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
                  TextButton(onPressed: () => _submit(retry: true), child: const Text('Retry')),
                ]),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _bottomPanel({
    required String status,
    required int current,
    required bool myTurn,
    required bool submittedThisRound,
    required String opponent,
  }) {
    if (status == 'scored') return const SizedBox.shrink();
    if (status == 'active' && _pendingState == _SendState.sending) return const SizedBox.shrink();
    if (myTurn && _pendingText == null) return _composerBox(current);
    if (status == 'active' && _pendingText != null) return const SizedBox.shrink();

    final round = status == 'active' ? rounds[current] : null;
    final (IconData icon, String title, String message) = switch (status) {
      'active' when submittedThisRound => (
          Icons.hourglass_top_rounded,
          'Waiting for opponent',
          'Your ${round!.label.toLowerCase()} is in. You\'ll see $opponent\'s as soon as they submit theirs.',
        ),
      'active' => (
          Icons.hourglass_top_rounded,
          'Waiting for opponent',
          '$opponent is writing their ${round!.label.toLowerCase()}. It\'ll show up here when it\'s in.',
        ),
      'awaiting_score' || 'scoring' => (
          Icons.gavel_rounded,
          'The judge is reading your debate',
          'Results usually arrive within an hour. You\'ll both see them here.',
        ),
      'score_failed' => (
          Icons.report_outlined,
          'This debate couldn\'t be scored',
          'Something went wrong with the judge. It\'s been flagged so we can take a look.',
        ),
      _ => (Icons.flag_outlined, 'This debate has ended', ''),
    };
    return _panel(
      child: Row(
        children: [
          Icon(icon, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleSmall),
                if (message.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(message, style: Theme.of(context).textTheme.bodySmall),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _panel({required Widget child}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: SafeArea(top: false, child: Padding(padding: const EdgeInsets.all(16), child: child)),
    );
  }

  Widget _composerBox(int current) {
    final round = rounds[current];
    final theme = Theme.of(context);
    return _panel(
      child: ValueListenableBuilder(
        valueListenable: _composer,
        builder: (context, value, _) {
          final words = countWords(value.text);
          final over = words > round.wordLimit;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Your ${round.label.toLowerCase()}', style: theme.textTheme.titleSmall),
              const SizedBox(height: 2),
              Text(round.prompt, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              if (_sendError != null) ...[const SizedBox(height: 12), ErrorBanner(_sendError!)],
              const SizedBox(height: 12),
              TextField(
                controller: _composer,
                minLines: 3,
                maxLines: 8,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Write your turn. Links to sources are welcome.'),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    over ? '${words - round.wordLimit} words over the limit' : '$words / ${round.wordLimit} words',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: over ? theme.colorScheme.error : theme.colorScheme.onSurfaceVariant,
                      fontWeight: over ? FontWeight.w600 : null,
                    ),
                  ),
                  const Spacer(),
                  FilledButton(
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                    onPressed: words == 0 || over ? null : _submit,
                    child: Text('Submit ${round.label.toLowerCase()}'),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _results(String opponent) {
    if (_scores.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mine = _scores.firstWhere((s) => s['user_id'] == _me, orElse: () => _scores.first);
    final theirs = _scores.firstWhere((s) => s['user_id'] != _me, orElse: () => _scores.last);
    final rubric = Map<String, dynamic>.from(mine['rubric_json'] as Map);
    final myTotal = (mine['total'] as num).toDouble();
    final theirTotal = (theirs['total'] as num).toDouble();
    final headline = myTotal == theirTotal
        ? 'It\'s a tie'
        : (myTotal > theirTotal ? 'You won on points' : '$opponent won on points');
    const criteria = {
      'evidence': 'Evidence',
      'logic': 'Logic',
      'responsiveness': 'Responsiveness',
      'clarity': 'Clarity',
      'civility': 'Civility',
    };

    Widget scoreColumn(String who, double score, bool highlight) => Expanded(
          child: Column(
            children: [
              Text(score.toStringAsFixed(1),
                  style: theme.textTheme.displaySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: highlight ? scheme.primary : scheme.onSurfaceVariant,
                  )),
              Text(who, style: theme.textTheme.labelLarge),
            ],
          ),
        );

    return Padding(
      padding: const EdgeInsets.only(top: 32),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Overline('Results'),
              const SizedBox(height: 4),
              Text(headline, style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text('Scored on how well you argued, not on which side is right.',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              const SizedBox(height: 20),
              Row(children: [
                scoreColumn('You', myTotal, myTotal >= theirTotal),
                scoreColumn(opponent, theirTotal, theirTotal >= myTotal),
              ]),
              Center(
                child: Text('out of 60 for argument quality',
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
              ),
              const Divider(height: 40),
              const Overline('Your scorecard'),
              const SizedBox(height: 12),
              for (final entry in criteria.entries) ...[
                Row(children: [
                  Expanded(child: Text(entry.value, style: theme.textTheme.titleSmall)),
                  Text('${rubric[entry.key]['score']} / 10', style: theme.textTheme.titleSmall),
                ]),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: (rubric[entry.key]['score'] as num) / 10,
                    minHeight: 6,
                    backgroundColor: scheme.surfaceContainerHighest,
                  ),
                ),
                const SizedBox(height: 6),
                Text(rubric[entry.key]['reasoning'] as String,
                    style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
                const SizedBox(height: 16),
              ],
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('The judge\'s advice for next time', style: theme.textTheme.titleSmall),
                    const SizedBox(height: 4),
                    Text(rubric['feedback'] as String, style: theme.textTheme.bodyMedium),
                  ],
                ),
              ),
              if (mine['flagged_for_review'] == true) ...[
                const SizedBox(height: 12),
                Text(
                  'The judge scored this debate twice and the results differed, so it\'s been flagged for a human check.',
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
