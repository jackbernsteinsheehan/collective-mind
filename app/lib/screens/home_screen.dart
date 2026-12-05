import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../main.dart';
import '../rounds.dart';
import '../widgets.dart';
import 'debate_screen.dart';
import 'find_debate_screen.dart';
import 'stances_screen.dart';

enum _Bucket { yourTurn, waiting, scoring, finished }

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _me = supabase.auth.currentUser!.id;
  late Future<List<Map<String, dynamic>>> _debates = _load();
  String? _handle;
  int? _rating;
  Map<String, dynamic>? _waiting; // your open match request, if any
  RealtimeChannel? _channel;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // RLS limits Realtime to debates you're in: new challenges, steps advancing
    // and debates finishing all arrive here. The poll is a backup in case a
    // live event is missed (dropped socket, app asleep).
    _channel = supabase
        .channel('my-debates')
        .onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'debates', callback: (_) => _refresh())
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'match_requests',
          callback: (payload) {
            if (payload.newRecord['status'] == 'matched' && mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('You\'ve got an opponent. Your opening is up.')),
              );
            }
            _refresh();
          },
        )
        .subscribe();
    _startPolling();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_channel != null) supabase.removeChannel(_channel!);
    _poll?.cancel();
    super.dispose();
  }

  void _startPolling() {
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(seconds: 15), (_) => _refresh());
  }

  // Catch anything missed while the app was in the background, and don't poll while it's there.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refresh();
      _startPolling();
    } else if (state == AppLifecycleState.paused) {
      _poll?.cancel();
    }
  }

  Future<List<Map<String, dynamic>>> _load() async {
    final (rows, waiting, profile) = await (
      supabase
          .from('debates')
          .select('id, status, current_round, created_at, issues(statement), turns(user_id, round), '
              'scores(user_id, total, rating_before, rating_after), peer_ratings(rater_id), '
              'a:profiles!debates_user_a_fkey(id, handle), b:profiles!debates_user_b_fkey(id, handle)')
          .order('created_at', ascending: false),
      supabase
          .from('match_requests')
          .select('id, created_at, issues(statement)')
          .eq('user_id', _me)
          .eq('status', 'waiting')
          .maybeSingle(),
      supabase.from('profiles').select('handle, rating').eq('id', _me).maybeSingle(),
    ).wait;
    if (mounted) {
      setState(() {
        _waiting = waiting;
        _handle = profile?['handle'] as String?;
        _rating = (profile?['rating'] as num?)?.round();
      });
    }
    return List<Map<String, dynamic>>.from(rows);
  }

  Future<void> _cancelSearch() async {
    try {
      await supabase.rpc('cancel_match_request');
    } on PostgrestException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
    _refresh();
  }

  Future<void> _findDebate() async {
    final result = await _open(const FindDebateScreen());
    if (result == 'queued' && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('You\'re in the queue. The debate will show up here as soon as we find someone.'),
      ));
    }
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    final next = _load();
    setState(() {
      _debates = next;
    });
    await next;
  }

  _Bucket _bucket(Map<String, dynamic> d) {
    switch (d['status']) {
      case 'active':
        final r = d['current_round'] as int;
        final iAmA = d['a']['id'] == _me;
        // RLS returns your own turns, so this tells whether you've done this step.
        final submitted = (d['turns'] as List).any((t) => t['user_id'] == _me && t['round'] == r);
        return rounds[r].isMyTurn(iAmA: iAmA) && !submitted ? _Bucket.yourTurn : _Bucket.waiting;
      case 'awaiting_score':
      case 'scoring':
        return _Bucket.scoring;
      default:
        return _Bucket.finished;
    }
  }

  Future<Object?> _open(Widget screen) async {
    final result = await Navigator.push<Object?>(context, MaterialPageRoute(builder: (_) => screen));
    _refresh();
    return result;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Debates'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.account_circle_outlined),
            tooltip: 'Account',
            onSelected: (value) {
              if (value == 'views') {
                _open(const StancesScreen());
              } else {
                supabase.auth.signOut();
              }
            },
            itemBuilder: (_) => [
              if (_handle != null)
                PopupMenuItem(
                  enabled: false,
                  child: Text('Signed in as $_handle${_rating != null ? ' · Rating $_rating' : ''}'),
                ),
              const PopupMenuItem(value: 'views', child: Text('Your views')),
              const PopupMenuItem(value: 'logout', child: Text('Log out')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.search_rounded),
        label: const Text('Find a debate'),
        onPressed: _waiting == null ? _findDebate : null,
      ),
      body: FutureBuilder(
        future: _debates,
        builder: (context, snap) {
          if (snap.hasError) {
            return EmptyState(
              icon: Icons.cloud_off_outlined,
              title: 'Couldn\'t load your debates',
              message: 'Check your connection and try again.',
              action: OutlinedButton(onPressed: _refresh, child: const Text('Try again')),
            );
          }
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final debates = snap.data!;
          if (debates.isEmpty && _waiting == null) {
            return EmptyState(
              icon: Icons.forum_outlined,
              title: 'No debates yet',
              message: 'We\'ll match you with someone who disagrees with you on a statement you took a side on.',
              action: FilledButton(onPressed: _findDebate, child: const Text('Find your first debate')),
            );
          }

          const titles = {
            _Bucket.yourTurn: 'Your turn',
            _Bucket.waiting: 'Waiting for opponent',
            _Bucket.scoring: 'Waiting for results',
            _Bucket.finished: 'Finished',
          };
          return RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
              children: [
                if (_waiting != null) ...[
                  const SizedBox(height: 8),
                  _SearchingCard(request: _waiting!, onCancel: _cancelSearch),
                ],
                for (final bucket in _Bucket.values)
                  if (debates.any((d) => _bucket(d) == bucket)) ...[
                    Padding(padding: const EdgeInsets.fromLTRB(4, 16, 4, 8), child: Overline(titles[bucket]!)),
                    for (final d in debates.where((d) => _bucket(d) == bucket))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _DebateCard(
                          debate: d,
                          me: _me,
                          highlight: bucket == _Bucket.yourTurn,
                          onTap: () => _open(DebateScreen(debateId: d['id'] as String)),
                        ),
                      ),
                  ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _DebateCard extends StatelessWidget {
  const _DebateCard({required this.debate, required this.me, required this.highlight, required this.onTap});
  final Map<String, dynamic> debate;
  final String me;
  final bool highlight;
  final VoidCallback onTap;

  String _status(String opponent) {
    switch (debate['status']) {
      case 'active':
        final r = debate['current_round'] as int;
        return 'Step ${r + 1} of ${rounds.length} · ${rounds[r].label}';
      case 'awaiting_score':
      case 'scoring':
        return iRated(debate, me) ? 'The judge is reading it' : 'The judge is reading it · rate $opponent while you wait';
      case 'scored':
        return 'Results are in';
      case 'forfeited':
        return 'Forfeited';
      case 'score_failed':
        return 'Couldn\'t be scored';
      default:
        return '';
    }
  }

  /// "Won · You 41.5 – 38.0 jim" for scored debates; null otherwise.
  Widget? _result(BuildContext context, String opponent) {
    if (debate['status'] != 'scored') return null;
    final scores = List<Map<String, dynamic>>.from(debate['scores'] as List? ?? const []);
    final mine = scores.where((x) => x['user_id'] == me).firstOrNull;
    final theirs = scores.where((x) => x['user_id'] != me).firstOrNull;
    if (mine == null || theirs == null) return null;

    final theme = Theme.of(context);
    final myTotal = (mine['total'] as num).toDouble();
    final theirTotal = (theirs['total'] as num).toDouble();
    final before = mine['rating_before'] as num?;
    final after = mine['rating_after'] as num?;
    final delta = before != null && after != null ? (after - before).round() : null;
    final (String label, Color color) = myTotal > theirTotal
        ? ('Won', const Color(0xFF15803D))
        : myTotal < theirTotal
            ? ('Lost', theme.colorScheme.error)
            : ('Tie', theme.colorScheme.onSurfaceVariant);

    return Row(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(999)),
          child: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text.rich(
            TextSpan(children: [
              const TextSpan(text: 'You '),
              TextSpan(text: myTotal.toStringAsFixed(1), style: const TextStyle(fontWeight: FontWeight.w700)),
              const TextSpan(text: '  –  '),
              TextSpan(text: theirTotal.toStringAsFixed(1), style: const TextStyle(fontWeight: FontWeight.w700)),
              TextSpan(text: ' $opponent'),
              if (delta != null)
                TextSpan(
                  text: '   ${delta >= 0 ? '+' : '−'}${delta.abs()} rating',
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
            ]),
            style: theme.textTheme.bodyMedium,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final iAmA = debate['a']['id'] == me;
    final opponent = (iAmA ? debate['b'] : debate['a'])['handle'];
    final active = debate['status'] == 'active';

    return Card(
      shape: highlight
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: theme.colorScheme.primary, width: 1.5),
            )
          : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SideChip(isFor: iAmA, prefix: 'You: '),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('vs $opponent',
                        style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        overflow: TextOverflow.ellipsis),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(debate['issues']['statement'] as String, style: theme.textTheme.titleMedium),
              const SizedBox(height: 12),
              if (active) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: (debate['current_round'] as int) / rounds.length,
                    minHeight: 4,
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              _result(context, opponent as String) ??
                  Text(_status(opponent), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Whether you've submitted your peer rating (RLS only returns your own).
bool iRated(Map<String, dynamic> debate, String me) =>
    (debate['peer_ratings'] as List? ?? const []).any((r) => r['rater_id'] == me);

class _SearchingCard extends StatelessWidget {
  const _SearchingCard({required this.request, required this.onCancel});
  final Map<String, dynamic> request;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statement = (request['issues'] as Map?)?['statement'] as String?;
    return Card(
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Looking for an opponent', style: theme.textTheme.titleSmall),
                  const SizedBox(height: 2),
                  Text(statement ?? 'Any statement you took a side on',
                      style: theme.textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
            TextButton(onPressed: onCancel, child: const Text('Cancel')),
          ],
        ),
      ),
    );
  }
}
