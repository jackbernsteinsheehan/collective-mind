import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../main.dart';
import 'debate_screen.dart';

/// Phase 1: challenge a specific user by handle. Matching replaces this in Phase 2.
class NewDebateScreen extends StatefulWidget {
  const NewDebateScreen({super.key});

  @override
  State<NewDebateScreen> createState() => _NewDebateScreenState();
}

class _NewDebateScreenState extends State<NewDebateScreen> {
  final _opponent = TextEditingController();
  late final Future<List<Map<String, dynamic>>> _issues =
      supabase.from('issues').select('id, statement').order('id').then(List<Map<String, dynamic>>.from);
  int? _issueId;
  String _side = 'for';
  bool _busy = false;
  String? _error;

  Future<void> _create() async {
    if (_issueId == null || _opponent.text.trim().isEmpty) {
      setState(() => _error = 'Pick an issue and enter your opponent\'s handle.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = await supabase.rpc('create_debate', params: {
        'p_issue_id': _issueId,
        'p_opponent_handle': _opponent.text.trim().replaceFirst('@', ''),
        'p_my_side': _side,
      }) as String;
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => DebateScreen(debateId: id)));
    } on PostgrestException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('New debate')),
      body: FutureBuilder(
        future: _issues,
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              DropdownButtonFormField<int>(
                initialValue: _issueId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Issue'),
                items: [
                  for (final issue in snap.data!)
                    DropdownMenuItem(value: issue['id'] as int, child: Text(issue['statement'] as String)),
                ],
                onChanged: (v) => setState(() => _issueId = v),
              ),
              const SizedBox(height: 16),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'for', label: Text('I argue FOR')),
                  ButtonSegment(value: 'against', label: Text('I argue AGAINST')),
                ],
                selected: {_side},
                onSelectionChanged: (s) => setState(() => _side = s.first),
              ),
              const SizedBox(height: 16),
              TextField(controller: _opponent, decoration: const InputDecoration(labelText: 'Opponent\'s handle')),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
              const SizedBox(height: 24),
              FilledButton(onPressed: _busy ? null : _create, child: const Text('Start debate')),
            ],
          );
        },
      ),
    );
  }
}
