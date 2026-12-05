import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../main.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _handle = TextEditingController();
  bool _signUp = false;
  bool _is18 = false;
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
          throw const AuthException('Handle must be 3–20 letters, numbers or underscores.');
        }
        if (!_is18) throw const AuthException('You must be 18 or older.');
        await supabase.auth.signUp(
          email: _email.text.trim(),
          password: _password.text,
          data: {'handle': _handle.text, 'is_18_plus': _is18},
        );
      } else {
        await supabase.auth.signInWithPassword(email: _email.text.trim(), password: _password.text);
      }
    } on AuthException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(24),
            children: [
              Text('Collective Mind', style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 8),
              const Text('Debate someone who disagrees. Get scored on how well you argue, not which side you\'re on.'),
              const SizedBox(height: 24),
              if (_signUp) ...[
                TextField(
                  controller: _handle,
                  decoration: const InputDecoration(labelText: 'Anonymous handle', helperText: 'Shown to opponents instead of your name'),
                ),
                const SizedBox(height: 12),
              ],
              TextField(controller: _email, decoration: const InputDecoration(labelText: 'Email'), keyboardType: TextInputType.emailAddress),
              const SizedBox(height: 12),
              TextField(controller: _password, decoration: const InputDecoration(labelText: 'Password'), obscureText: true),
              if (_signUp)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _is18,
                  onChanged: (v) => setState(() => _is18 = v ?? false),
                  title: const Text('I am 18 or older'),
                ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
              const SizedBox(height: 16),
              FilledButton(onPressed: _busy ? null : _submit, child: Text(_signUp ? 'Sign up' : 'Log in')),
              TextButton(
                onPressed: () => setState(() => _signUp = !_signUp),
                child: Text(_signUp ? 'Have an account? Log in' : 'New here? Sign up'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
