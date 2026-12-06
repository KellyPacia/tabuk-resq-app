import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

class OtpScreen extends StatefulWidget {
  final String email;
  const OtpScreen({super.key, required this.email});

  @override
  State<OtpScreen> createState() => _OtpScreenState();
}

class _OtpScreenState extends State<OtpScreen> {
  final code = TextEditingController();
  bool busy = false;
  bool resending = false;
  int countdown = 60;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _startCountdown();
    code.addListener(_onCodeChanged);
  }

  void _onCodeChanged() {
    if (code.text.length == 6 && !busy) {
      verify();
    }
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

  Future<void> verify() async {
    if (busy) return;
    if (code.text.trim().length != 6) {
      showMsg(context, 'Enter the 6-digit code.');
      return;
    }
    setState(() => busy = true);
    try {
      await context.read<AuthState>().verifyRegisterOtp(
            email: widget.email,
            otp: code.text.trim(),
          );
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> resend() async {
    if (resending || countdown > 0) return;
    setState(() => resending = true);
    try {
      await context.read<AuthState>().resendRegisterOtp(widget.email);
      if (!mounted) return;
      showMsg(context, 'Code sent.');
      _startCountdown();
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    } finally {
      if (mounted) setState(() => resending = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    code.removeListener(_onCodeChanged);
    code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Verify email')),
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(24), children: [
            Text('We sent a 6-digit code to ${widget.email}',
                style: const TextStyle(color: kMute)),
            const SizedBox(height: 6),
            const Text('The code expires in 10 minutes.',
                style: TextStyle(color: kMute, fontSize: 12)),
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
            FilledButton(
              onPressed: busy ? null : verify,
              child: Text(busy ? 'Verifying...' : 'Verify'),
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
