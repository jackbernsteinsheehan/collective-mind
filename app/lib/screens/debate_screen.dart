import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../main.dart';
import '../rounds.dart';

enum _SendState { sending, failed }

class DebateScreen extends StatefulWidget {
  const DebateScreen({super.key, required this.debateId});
  final String debateId;

  @override
  State<DebateScreen> createState() => _DebateScreenState();
}

class _DebateScreenState extends State<DebateScreen> {
  final _composer = TextEditingController();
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
    // Opponent turns stay hidden by RLS until both sides submit a round, and the
    // round advancing is a debates UPDATE, so reload on either table changing.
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
      setState(() {
        _debate = debate;
        _turns = List<Map<String, dynamic>>.from(turns);
        _scores = List<Map<String, dynamic>>.from(scores);
        _loadError = null;
        if (_pendingId != null && _turns.any((t) => t['id'] == _pendingId)) _clearPending();
      });
    } on PostgrestException catch (e) {
      if (mounted) setState(() => _loadError = e.message);
    }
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
      final message = details is Map && details['error'] is String ? details['error'] as String : 'Could not send your turn.';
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
          _sendError = 'Network error. Tap retry.';
          _pendingState = _SendState.failed;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _debate;
    if (_loadError != null) return Scaffold(appBar: AppBar(), body: Center(child: Text(_loadError!)));
    if (d == null) return Scaffold(appBar: AppBar(), body: const Center(child: CircularProgressIndicator()));

    final iAmA = d['user_a'] == _me;
    final opponent = (iAmA ? d['b'] : d['a'])['handle'];
    final current = d['current_round'] as int;
    final active = d['status'] == 'active';
    final submittedThisRound = _turns.any((t) => t['user_id'] == _me && t['round'] == current);

    return Scaffold(
      appBar: AppBar(title: Text('vs @$opponent')),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(d['issues']['statement'] as String, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 4),
                Text('You argue ${iAmA ? 'FOR' : 'AGAINST'}'),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                for (var r = 0; r < rounds.length && r <= current; r++) ..._roundSection(r, current, active),
                if (_pendingText != null) _turnCard(_pendingText!, mine: true, state: _pendingState),
                if (d['status'] == 'scored') _results(iAmA),
                if (d['status'] == 'awaiting_score' || d['status'] == 'scoring')
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Debate finished. The judge usually scores within an hour.', textAlign: TextAlign.center),
                  ),
              ],
            ),
          ),
          if (_sendError != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(_sendError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          if (active && !submittedThisRound && _pendingText == null) _composerBox(current),
          if (active && submittedThisRound)
            const Padding(padding: EdgeInsets.all(16), child: Text('Submitted. Waiting for your opponent.')),
        ],
      ),
    );
  }

  List<Widget> _roundSection(int r, int current, bool active) {
    final turns = _turns.where((t) => t['round'] == r).toList()
      ..sort((x, y) => (x['user_id'] == _me ? 0 : 1).compareTo(y['user_id'] == _me ? 0 : 1));
    return [
      Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 4),
        child: Text(rounds[r].label.toUpperCase(), style: Theme.of(context).textTheme.labelLarge),
      ),
      for (final t in turns) _turnCard(t['body'] as String, mine: t['user_id'] == _me),
      if (r == current && active && turns.length < 2 && turns.any((t) => t['user_id'] == _me))
        const Text('Opponent\'s turn is hidden until they submit.', style: TextStyle(fontStyle: FontStyle.italic)),
    ];
  }

  Widget _turnCard(String body, {required bool mine, _SendState? state}) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Card(
          color: mine ? scheme.primaryContainer : scheme.surfaceContainer,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(mine ? 'You' : 'Opponent', style: Theme.of(context).textTheme.labelMedium),
                const SizedBox(height: 4),
                SelectableText(body),
                if (state == _SendState.sending) const Text('Sending…', style: TextStyle(fontSize: 12)),
                if (state == _SendState.failed)
                  TextButton(onPressed: () => _submit(retry: true), child: const Text('Failed. Retry')),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _composerBox(int current) {
    final round = rounds[current];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: ValueListenableBuilder(
          valueListenable: _composer,
          builder: (context, value, _) {
            final words = countWords(value.text);
            final over = words > round.wordLimit;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(round.prompt, style: Theme.of(context).textTheme.bodySmall),
                const SizedBox(height: 4),
                TextField(
                  controller: _composer,
                  minLines: 3,
                  maxLines: 8,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    hintText: round.label,
                    counterText: '$words / ${round.wordLimit} words',
                    counterStyle: over ? TextStyle(color: Theme.of(context).colorScheme.error) : null,
                  ),
                ),
                FilledButton(
                  onPressed: words == 0 || over ? null : _submit,
                  child: const Text('Submit turn'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _results(bool iAmA) {
    if (_scores.isEmpty) return const SizedBox.shrink();
    final mine = _scores.firstWhere((s) => s['user_id'] == _me, orElse: () => _scores.first);
    final theirs = _scores.firstWhere((s) => s['user_id'] != _me, orElse: () => _scores.last);
    final rubric = Map<String, dynamic>.from(mine['rubric_json'] as Map);
    final won = (mine['total'] as num) > (theirs['total'] as num);
    final tied = (mine['total'] as num) == (theirs['total'] as num);

    return Card(
      margin: const EdgeInsets.only(top: 24),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tied ? 'Tie' : (won ? 'You won on points' : 'Your opponent won on points'),
                style: Theme.of(context).textTheme.titleLarge),
            Text('Argument quality: ${mine['argument_score']} / 60 (opponent: ${theirs['argument_score']})'),
            const SizedBox(height: 12),
            for (final c in ['evidence', 'logic', 'responsiveness', 'clarity', 'civility'])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${c[0].toUpperCase()}${c.substring(1)}: ${rubric[c]['score']} / 10',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    Text(rubric[c]['reasoning'] as String),
                  ],
                ),
              ),
            const Divider(),
            Text(rubric['feedback'] as String),
          ],
        ),
      ),
    );
  }
}
