import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../main.dart';
import '../theme.dart';
import '../widgets.dart';
import 'debate_screen.dart';
import 'new_debate_screen.dart';
import 'stances_screen.dart';

/// Joins the matching queue. Either pick a statement and a side (which saves
/// your stance on it), or "Match me on anything" using the stances you've saved.
/// Pops with 'queued' if nobody suitable was waiting yet; opens the debate if someone was.
class FindDebateScreen extends StatefulWidget {
  const FindDebateScreen({super.key});

  @override
  State<FindDebateScreen> createState() => _FindDebateScreenState();
}

class _FindDebateScreenState extends State<FindDebateScreen> {
  final _me = supabase.auth.currentUser!.id;
  late Future<List<Map<String, dynamic>>> _issues = _load();
  Map<int, int> _stances = {};
  Map<String, dynamic>? _issue; // set = choosing a side for this statement
  bool _busy = false;
  String? _error;

  Future<List<Map<String, dynamic>>> _load() async {
    final (issues, stances) = await (
      supabase.from('issues').select('id, statement').order('id'),
      supabase.from('stances').select('issue_id, value').eq('user_id', _me),
    ).wait;
    _stances = {for (final s in stances) s['issue_id'] as int: s['value'] as int};
    return List<Map<String, dynamic>>.from(issues);
  }

  int get _clearCount => _stances.values.where((v) => v != 0).length;

  Future<void> _join(int? issueId, {bool? agree}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (issueId != null && agree != null) {
        // Keep "strongly" if they already said it on the same side.
        final current = _stances[issueId] ?? 0;
        final value = agree ? (current > 0 ? current : 1) : (current < 0 ? current : -1);
        await supabase.from('stances').upsert({'user_id': _me, 'issue_id': issueId, 'value': value});
        _stances[issueId] = value;
      }
      final result = await supabase.rpc('request_match', params: {'p_issue_id': issueId}) as Map<String, dynamic>;
      if (!mounted) return;
      final debateId = result['debate_id'] as String?;
      if (debateId != null) {
        Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => DebateScreen(debateId: debateId)));
      } else {
        Navigator.pop(context, 'queued');
      }
    } on PostgrestException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editViews() async {
    final changed = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => const StancesScreen()));
    if (changed == true && mounted) setState(() => _issues = _load());
  }

  void _back() {
    if (_issue == null) {
      Navigator.pop(context);
    } else {
      setState(() {
        _issue = null;
        _error = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _issue == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: _issue == null ? null : IconButton(icon: const Icon(Icons.arrow_back), tooltip: 'Back', onPressed: _back),
          title: Text(_issue == null ? 'Find a debate' : 'Choose your side'),
        ),
        body: FutureBuilder(
          future: _issues,
          builder: (context, snap) {
            if (snap.hasError) {
              return const EmptyState(
                icon: Icons.cloud_off_outlined,
                title: 'Couldn\'t load statements',
                message: 'Check your connection and try again.',
              );
            }
            if (!snap.hasData) return const Center(child: CircularProgressIndicator());
            return AbsorbPointer(
              absorbing: _busy,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: KeyedSubtree(
                  key: ValueKey(_issue?['id']),
                  child: _issue == null ? _pickStatement(snap.data!) : _pickSide(_issue!),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _pickStatement(List<Map<String, dynamic>> issues) {
    final theme = Theme.of(context);
    final clear = _clearCount;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Text('We\'ll pair you with someone on the other side, at a similar skill level.', style: theme.textTheme.bodyLarge),
        if (_error != null) ...[const SizedBox(height: 16), ErrorBanner(_error!)],
        const SizedBox(height: 16),
        ChoiceCard(
          selected: clear > 0,
          onTap: clear > 0 ? () => _join(null) : _editViews,
          child: Row(
            children: [
              Icon(Icons.shuffle_rounded,
                  color: clear > 0 ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant, size: 28),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Match me on anything', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(
                      clear > 0
                          ? 'Fastest. Uses the $clear statement${clear == 1 ? '' : 's'} you\'ve taken a side on.'
                          : 'Take a side on a few statements first. Tap to do it now.',
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              if (_busy)
                const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
              else
                Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
            ],
          ),
        ),
        const SizedBox(height: 24),
        const Overline('Or pick a statement'),
        const SizedBox(height: 8),
        for (final issue in issues)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: ChoiceCard(
              selected: false,
              onTap: () => setState(() {
                _issue = issue;
                _error = null;
              }),
              child: Row(
                children: [
                  Expanded(child: Text(issue['statement'] as String, style: theme.textTheme.bodyLarge)),
                  Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.center,
          children: [
            TextButton(onPressed: _editViews, child: const Text('Your views')),
            TextButton(
              onPressed: () =>
                  Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const NewDebateScreen())),
              child: const Text('Challenge someone by handle'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _pickSide(Map<String, dynamic> issue) {
    final theme = Theme.of(context);
    final current = _stances[issue['id']] ?? 0;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Overline('The statement'),
                const SizedBox(height: 8),
                Text(issue['statement'] as String,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 24),
        Text('Where do you stand?', style: theme.textTheme.bodyLarge),
        const SizedBox(height: 4),
        Text('You\'ll argue your real view against someone who holds the opposite one. Only your opponent sees your side.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        if (_error != null) ...[const SizedBox(height: 16), ErrorBanner(_error!)],
        const SizedBox(height: 12),
        for (final agree in [true, false])
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: ChoiceCard(
              selected: agree ? current > 0 : current < 0,
              color: sideColor(isFor: agree),
              onTap: () => _join(issue['id'] as int, agree: agree),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SideChip(isFor: agree),
                          const SizedBox(height: 8),
                          Text(agree ? 'I agree with this statement' : 'I disagree with this statement',
                              style: theme.textTheme.titleMedium),
                        ],
                      ),
                    ),
                    if (_busy)
                      const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
                    else
                      Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
