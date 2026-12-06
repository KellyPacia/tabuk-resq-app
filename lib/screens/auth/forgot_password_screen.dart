import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models.dart';
import '../../services/api.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

class ForgotPasswordScreen extends StatefulWidget {
  final String initialEmail;
  const ForgotPasswordScreen({super.key, this.initialEmail = ''});

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  late final TextEditingController email = TextEditingController(text: widget.initialEmail);
  bool busy = false;

  bool _validEmail(String v) =>
      RegExp(r'^[A-Za-z0-9._%+-]+@gmail\.com$').hasMatch(v.trim());

  Future<void> submit() async {
    final e = email.text.trim();
    if (!_validEmail(e)) {
      showMsg(context, 'Enter a valid Gmail address.');
      return;
    }
    setState(() => busy = true);
    try {
      await Api.instance.requestPasswordReset(e);
      if (!mounted) return;
      showMsg(context, 'If the email is registered, a code was sent');
      final result = await Navigator.push<String>(
        context,
        MaterialPageRoute(builder: (_) => ResetPasswordScreen(email: e)),
      );
      if (!mounted) return;
      Navigator.pop(context, result ?? e);
    } catch (err) {
      if (mounted) {
        final ex = err is ApiException ? err : null;
        if (ex != null && ex.statusCode == 429) {
          showMsg(context, 'Too many tries, please wait');
        } else if (ex != null && ex.statusCode == 503) {
          showMsg(context, 'Email could not be sent, try again');
        } else {
          showMsg(context, errorText(err));
        }
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Forgot password')),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(24), children: [
            const Text('Enter your Gmail address and we will send a reset code.',
                style: TextStyle(color: kMute)),
            const SizedBox(height: 24),
            Field('Email', controller: email, keyboard: TextInputType.emailAddress),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: busy ? null : submit,
              child: Text(busy ? 'Sending...' : 'Send code'),
            ),
          ]),
        ),
      );
}

class ResetPasswordScreen extends StatefulWidget {
  final String email;
  const ResetPasswordScreen({super.key, required this.email});

  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen> {
  final code = TextEditingController();
  final pw = TextEditingController();
  final pw2 = TextEditingController();
  bool busy = false;
  bool resending = false;
  int countdown = 60;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _startCountdown();
  }

  void _startCountdown() {
    _timer?.cancel();
    setState(() => countdown = 60);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (countdown <= 1) {
        t.cancel();
        setState(() => countdown = 0);
      } else {
        setState(() => countdown -= 1);
      }
    });
  }

  Future<void> resend() async {
    if (resending || countdown > 0) return;
    setState(() => resending = true);
    try {
      await Api.instance.requestPasswordReset(widget.email);
      if (!mounted) return;
      showMsg(context, 'If the email is registered, a code was sent');
      _startCountdown();
    } catch (err) {
      if (mounted) {
        final ex = err is ApiException ? err : null;
        if (ex != null && ex.statusCode == 429) {
          showMsg(context, 'Too many tries, please wait');
        } else if (ex != null && ex.statusCode == 503) {
          showMsg(context, 'Email could not be sent, try again');
        } else {
          showMsg(context, errorText(err));
        }
      }
    } finally {
      if (mounted) setState(() => resending = false);
    }
  }

  Future<void> reset() async {
    if (busy) return;
    if (code.text.trim().length != 6) {
      showMsg(context, 'Enter the 6-digit code.');
      return;
    }
    if (pw.text.length < 8) {
      showMsg(context, 'Password must be at least 8 characters.');
      return;
    }
    if (pw.text != pw2.text) {
      showMsg(context, 'Passwords do not match.');
      return;
    }
    setState(() => busy = true);
    try {
      await Api.instance.resetPassword(
        email: widget.email,
        otp: code.text.trim(),
        password: pw.text,
      );
      if (!mounted) return;
      showMsg(context, 'Password changed. Please log in.');
      Navigator.pop(context, widget.email);
    } catch (err) {
      if (mounted) {
        final ex = err is ApiException ? err : null;
        if (ex != null && ex.statusCode == 422) {
          final m = ex.message;
          final generic = m.isEmpty || m == 'Some details are invalid. Please check your entries.';
          showMsg(context, generic ? 'Wrong or expired code.' : m);
        } else if (ex != null && ex.statusCode == 429) {
          showMsg(context, 'Too many tries, please wait');
        } else if (ex != null && ex.statusCode == 503) {
          showMsg(context, 'Email could not be sent, try again');
        } else {
          showMsg(context, errorText(err));
        }
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    code.dispose();
    pw.dispose();
    pw2.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Reset password')),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(24), children: [
            Text('We sent a 6-digit code to ${widget.email}',
                style: const TextStyle(color: kMute)),
            const SizedBox(height: 24),
            TextField(
              controller: code,
              keyboardType: TextInputType.number,
              maxLength: 6,
              autofocus: true,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 24, letterSpacing: 8),
              decoration: const InputDecoration(
                labelText: 'Verification code',
                counterText: '',
              ),
            ),
            const SizedBox(height: 12),
            Field('New password (8 or more characters)', controller: pw, obscure: true),
            Field('Confirm password', controller: pw2, matchController: pw, obscure: true),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: busy ? null : reset,
              child: Text(busy ? 'Resetting...' : 'Reset password'),
            ),
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: (resending || countdown > 0) ? null : resend,
              child: Text(
                countdown > 0
                    ? 'Resend code (${countdown}s)'
                    : (resending ? 'Sending...' : 'Resend code'),
              ),
            ),
          ]),
        ),
      );
}