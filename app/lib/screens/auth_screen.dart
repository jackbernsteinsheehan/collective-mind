import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../main.dart';
import '../widgets.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _handle = TextEditingController();
  bool _signUp = true;
  bool _is18 = false;
  bool _showPassword = false;
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_signUp) {
        if (!RegExp(r'^[A-Za-z0-9_]{3,20}$').hasMatch(_handle.text)) {
          throw const AuthException('Handles are 3–20 characters: letters, numbers and underscores.');
        }
        if (!_is18) throw const AuthException('You need to be 18 or older to join.');
        await supabase.auth.signUp(
          email: _email.text.trim(),
          password: _password.text,
          data: {'handle': _handle.text, 'is_18_plus': _is18},
        );
      } else {
        await supabase.auth.signInWithPassword(email: _email.text.trim(), password: _password.text);
      }
    } on AuthException catch (e) {
      setState(() => _error = _friendly(e.message));
    } catch (_) {
      setState(() => _error = 'Couldn\'t reach the server. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _friendly(String message) {
    final m = message.toLowerCase();
    if (m.contains('invalid login')) return 'That email and password don\'t match.';
    if (m.contains('already registered')) return 'There\'s already an account with that email. Try logging in.';
    if (m.contains('database error')) return 'That handle is taken. Try another.';
    if (m.contains('password should be')) return 'Use a password with at least 6 characters.';
    if (m.contains('valid email') || m.contains('invalid format')) return 'That doesn\'t look like an email address.';
    return message;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(24),
              children: [
                Icon(Icons.forum_rounded, size: 48, color: theme.colorScheme.primary),
                const SizedBox(height: 16),
                Text('Argue well.\nGet scored fairly.',
                    style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700, height: 1.15)),
                const SizedBox(height: 12),
                Text(
                  'Debate someone who sees it differently. You\'re scored on how well you argue, never on which side you take.',
                  style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
                const SizedBox(height: 32),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('Sign up')),
                    ButtonSegment(value: false, label: Text('Log in')),
                  ],
                  selected: {_signUp},
                  showSelectedIcon: false,
                  onSelectionChanged: (s) => setState(() {
                    _signUp = s.first;
                    _error = null;
                  }),
                ),
                const SizedBox(height: 24),
                if (_signUp) ...[
                  TextField(
                    controller: _handle,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: 'Handle',
                      helperText: 'This is all opponents see. No real names.',
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                TextField(
                  controller: _email,
                  autocorrect: false,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email'),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _password,
                  obscureText: !_showPassword,
                  onSubmitted: (_) => _busy ? null : _submit(),
                  decoration: InputDecoration(
                    labelText: 'Password',
                    helperText: _signUp ? 'At least 6 characters' : null,
                    suffixIcon: IconButton(
                      tooltip: _showPassword ? 'Hide password' : 'Show password',
                      icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      onPressed: () => setState(() => _showPassword = !_showPassword),
                    ),
                  ),
                ),
                if (_signUp) ...[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _is18,
                    onChanged: (v) => setState(() => _is18 = v ?? false),
                    title: const Text('I\'m 18 or older'),
                  ),
                ],
                if (_error != null) ...[const SizedBox(height: 16), ErrorBanner(_error!)],
                const SizedBox(height: 24),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  child: _busy
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                      : Text(_signUp ? 'Create account' : 'Log in'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
