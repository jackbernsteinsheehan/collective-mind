import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../main.dart';
import '../theme.dart';
import '../widgets.dart';
import 'debate_screen.dart';

/// Three-step flow: issue → side → opponent.
/// Phase 1 challenges a specific user by handle; matching replaces step 3 in Phase 2.
class NewDebateScreen extends StatefulWidget {
  const NewDebateScreen({super.key});

  @override
  State<NewDebateScreen> createState() => _NewDebateScreenState();
}

class _NewDebateScreenState extends State<NewDebateScreen> {
  static const _titles = ['Pick an issue', 'Choose your side', 'Who are you debating?'];

  final _opponent = TextEditingController();
  late final Future<List<Map<String, dynamic>>> _issues =
      supabase.from('issues').select('id, statement').order('id').then(List<Map<String, dynamic>>.from);
  int _step = 0;
  Map<String, dynamic>? _issue;
  bool? _isFor;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _opponent.dispose();
    super.dispose();
  }

  void _back() {
    if (_step == 0) {
      Navigator.pop(context);
    } else {
      setState(() {
        _step--;
        _error = null;
      });
    }
  }

  Future<void> _create() async {
    final handle = _opponent.text.trim().replaceFirst('@', '');
    if (handle.isEmpty) {
      setState(() => _error = 'Enter your opponent\'s handle.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final id = await supabase.rpc('create_debate', params: {
        'p_issue_id': _issue!['id'],
        'p_opponent_handle': handle,
        'p_my_side': _isFor! ? 'for' : 'against',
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
    final theme = Theme.of(context);
    return PopScope(
      // System back / swipe goes to the previous step instead of leaving.
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: Icon(_step == 0 ? Icons.close : Icons.arrow_back),
            tooltip: _step == 0 ? 'Cancel' : 'Back',
            onPressed: _back,
          ),
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_titles[_step]),
              Text('Step ${_step + 1} of 3',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(3),
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: (_step + 1) / 3),
              duration: const Duration(milliseconds: 250),
              builder: (context, value, _) => LinearProgressIndicator(
                value: value,
                minHeight: 3,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
              ),
            ),
          ),
        ),
        body: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween(begin: const Offset(0.04, 0), end: Offset.zero).animate(animation),
              child: child,
            ),
          ),
          child: KeyedSubtree(
            key: ValueKey(_step),
            child: switch (_step) {
              0 => _issueStep(),
              1 => _sideStep(),
              _ => _opponentStep(),
            },
          ),
        ),
      ),
    );
  }

  Widget _issueStep() {
    final theme = Theme.of(context);
    return FutureBuilder(
      future: _issues,
      builder: (context, snap) {
        if (snap.hasError) {
          return const EmptyState(
            icon: Icons.cloud_off_outlined,
            title: 'Couldn\'t load issues',
            message: 'Check your connection and try again.',
          );
        }
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            Text('What do you want to debate?', style: theme.textTheme.bodyLarge),
            const SizedBox(height: 16),
            for (final issue in snap.data!)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _ChoiceCard(
                  selected: _issue?['id'] == issue['id'],
                  onTap: () => setState(() {
                    _issue = issue;
                    _step = 1;
                  }),
                  child: Row(
                    children: [
                      Expanded(child: Text(issue['statement'] as String, style: theme.textTheme.bodyLarge)),
                      Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _sideStep() {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        _statementCard(),
        const SizedBox(height: 24),
        Text('Where do you stand?', style: theme.textTheme.bodyLarge),
        const SizedBox(height: 12),
        for (final isFor in [true, false])
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _ChoiceCard(
              selected: _isFor == isFor,
              color: sideColor(isFor: isFor),
              onTap: () => setState(() {
                _isFor = isFor;
                _step = 2;
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SideChip(isFor: isFor),
                          const SizedBox(height: 8),
                          Text(isFor ? 'I agree with this statement' : 'I disagree with this statement',
                              style: theme.textTheme.titleMedium),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _opponentStep() {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        _statementCard(showSide: true),
        const SizedBox(height: 24),
        TextField(
          controller: _opponent,
          autofocus: true,
          autocorrect: false,
          textInputAction: TextInputAction.go,
          onSubmitted: (_) => _busy ? null : _create(),
          decoration: const InputDecoration(
            labelText: 'Their handle',
            helperText: 'The debate shows up in their list right away.',
          ),
        ),
        if (_error != null) ...[const SizedBox(height: 16), ErrorBanner(_error!)],
        const SizedBox(height: 24),
        FilledButton(
          onPressed: _busy ? null : _create,
          child: _busy
              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
              : const Text('Start debate'),
        ),
        const SizedBox(height: 24),
        Text(
          'How it works: you both write an opening without seeing each other\'s. Then you take turns with '
          'rebuttals and one question each, sum up each other\'s position, and close. An AI judge scores how '
          'well you each argued, not who\'s right.',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }

  /// The chosen statement (and side, once picked). Tap to go back and change it.
  Widget _statementCard({bool showSide = false}) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => _step = 0),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(child: Overline('The statement')),
                  Text('Change', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.primary)),
                ],
              ),
              const SizedBox(height: 8),
              Text(_issue!['statement'] as String,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
              if (showSide && _isFor != null) ...[
                const SizedBox(height: 12),
                SideChip(isFor: _isFor!, prefix: 'You\'re arguing '),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({required this.selected, required this.onTap, required this.child, this.color});
  final bool selected;
  final VoidCallback onTap;
  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = color ?? scheme.primary;
    return Card(
      color: selected ? accent.withValues(alpha: 0.08) : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: selected ? accent : scheme.outlineVariant, width: selected ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(14), child: child),
      ),
    );
  }
}
