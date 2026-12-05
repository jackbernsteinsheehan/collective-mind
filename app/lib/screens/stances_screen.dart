import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../main.dart';
import '../widgets.dart';

/// "Your views": optional stances, −2 (strongly disagree) to +2 (strongly agree).
/// Picking a side in Find a debate saves a stance too; answering more here gives
/// "Match me on anything" more to work with. Private (RLS: owner only).
class StancesScreen extends StatefulWidget {
  const StancesScreen({super.key});

  @override
  State<StancesScreen> createState() => _StancesScreenState();
}

const stanceLabels = {
  -2: 'Strongly disagree',
  -1: 'Disagree',
  0: 'Not sure',
  1: 'Agree',
  2: 'Strongly agree',
};

class _StancesScreenState extends State<StancesScreen> {
  final _me = supabase.auth.currentUser!.id;
  late final Future<List<Map<String, dynamic>>> _issues = _load();
  final Map<int, int> _values = {};
  bool _busy = false;
  String? _error;

  Future<List<Map<String, dynamic>>> _load() async {
    final issues = await supabase.from('issues').select('id, statement').order('id');
    final stances = await supabase.from('stances').select('issue_id, value').eq('user_id', _me);
    for (final s in stances) {
      _values[s['issue_id'] as int] = s['value'] as int;
    }
    return List<Map<String, dynamic>>.from(issues);
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await supabase.from('stances').upsert([
        for (final e in _values.entries) {'user_id': _me, 'issue_id': e.key, 'value': e.value},
      ]);
      if (mounted) Navigator.pop(context, true);
    } on PostgrestException catch (_) {
      if (mounted) setState(() => _error = 'Couldn\'t save your answers. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Your views'),
      ),
      body: FutureBuilder(
        future: _issues,
        builder: (context, snap) {
          if (snap.hasError) {
            return const EmptyState(
              icon: Icons.cloud_off_outlined,
              title: 'Couldn\'t load the questions',
              message: 'Check your connection and try again.',
            );
          }
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final issues = snap.data!;
          final clear = _values.values.where((v) => v != 0).length;

          return Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                  children: [
                    Text(
                      'Optional. The more statements you take a side on, the more often "Match me on anything" '
                      'finds you someone. Skip any you don\'t have a view on.',
                      style: theme.textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 8),
                    Row(children: [
                      Icon(Icons.lock_outline, size: 16, color: theme.colorScheme.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text('Private. Nobody else ever sees your answers.',
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                      ),
                    ]),
                    const SizedBox(height: 16),
                    for (final issue in issues) ...[
                      _question(issue),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  border: Border(top: BorderSide(color: theme.colorScheme.outlineVariant)),
                ),
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_error != null) ...[ErrorBanner(_error!), const SizedBox(height: 12)],
                        Text(
                          clear == 0
                              ? 'You haven\'t taken a side on anything yet.'
                              : '"Match me on anything" can use $clear statement${clear == 1 ? '' : 's'}.',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),
                        FilledButton(
                          onPressed: _busy ? null : _save,
                          child: _busy
                              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                              : const Text('Save'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _question(Map<String, dynamic> issue) {
    final theme = Theme.of(context);
    final id = issue['id'] as int;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(issue['statement'] as String, style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in stanceLabels.entries)
                  ChoiceChip(
                    label: Text(e.value),
                    selected: _values[id] == e.key,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _values[id] = e.key),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
