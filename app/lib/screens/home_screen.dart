import 'package:flutter/material.dart';

import '../main.dart';
import '../rounds.dart';
import 'debate_screen.dart';
import 'new_debate_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late Future<List<Map<String, dynamic>>> _debates = _load();

  Future<List<Map<String, dynamic>>> _load() async {
    final rows = await supabase
        .from('debates')
        .select('id, status, current_round, created_at, issues(statement), '
            'a:profiles!debates_user_a_fkey(id, handle), b:profiles!debates_user_b_fkey(id, handle)')
        .order('created_at', ascending: false);
    return List<Map<String, dynamic>>.from(rows);
  }

  void _refresh() => setState(() => _debates = _load());

  String _statusLabel(Map<String, dynamic> d) {
    switch (d['status']) {
      case 'active':
        final r = d['current_round'] as int;
        return 'Round ${r + 1} of ${rounds.length}: ${rounds[r].label}';
      case 'awaiting_score':
      case 'scoring':
        return 'Waiting for the judge';
      case 'scored':
        return 'Results ready';
      case 'score_failed':
        return 'Scoring failed';
      default:
        return d['status'] as String;
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = supabase.auth.currentUser!.id;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Your debates'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _refresh),
          IconButton(icon: const Icon(Icons.logout), onPressed: () => supabase.auth.signOut()),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.add),
        label: const Text('New debate'),
        onPressed: () async {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => const NewDebateScreen()));
          _refresh();
        },
      ),
      body: FutureBuilder(
        future: _debates,
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('Could not load debates: ${snap.error}'));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final debates = snap.data!;
          if (debates.isEmpty) return const Center(child: Text('No debates yet. Start one!'));
          return RefreshIndicator(
            onRefresh: () async => _refresh(),
            child: ListView.separated(
              itemCount: debates.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final d = debates[i];
                final iAmA = d['a']['id'] == me;
                final opponent = (iAmA ? d['b'] : d['a'])['handle'];
                return ListTile(
                  title: Text(d['issues']['statement'] as String),
                  subtitle: Text('vs @$opponent · you argue ${iAmA ? 'FOR' : 'AGAINST'}\n${_statusLabel(d)}'),
                  isThreeLine: true,
                  onTap: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => DebateScreen(debateId: d['id'] as String)),
                    );
                    _refresh();
                  },
                );
              },
            ),
          );
        },
      ),
    );
  }
}
