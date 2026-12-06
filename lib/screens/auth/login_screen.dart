import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../config.dart';
import '../../models.dart';
import '../../state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import 'forgot_password_screen.dart';
import 'register.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final id = TextEditingController();
  final pw = TextEditingController();
  bool busy = false;

  Future<void> openForgot() async {
    final result = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => ForgotPasswordScreen(initialEmail: id.text.trim())),
    );
    if (!mounted || result == null || result.isEmpty) return;
    id.text = result;
    pw.clear();
  }

  Future<void> submit() async {
    if (id.text.trim().isEmpty || pw.text.isEmpty) {
      showMsg(context, 'Enter your email or mobile number and password.');
      return;
    }
    setState(() => busy = true);
    try {
      await context.read<AuthState>().signIn(id.text.trim(), pw.text);
    } catch (e) {
      if (mounted) {
        if (e is ApiException && e.statusCode == 429) {
          showMsg(context, 'Too many attempts. Please wait a minute and try again.');
        } else {
          showMsg(context, errorText(e));
        }
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    id.dispose();
    pw.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: ListView(padding: const EdgeInsets.all(24), children: [
            const SizedBox(height: 32),
            const Text(appName, style: TextStyle(fontSize: 32, fontWeight: FontWeight.w800, color: kNavy)),
            const Text('Emergency Incident Reporting, Dispatch, and Monitoring System',
                style: TextStyle(color: kMute)),
            const SizedBox(height: 32),
            Field('Email or mobile number', controller: id, keyboard: TextInputType.emailAddress),
            Field('Password', controller: pw, obscure: true),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: openForgot,
                child: const Text('Forgot password?'),
              ),
            ),
            const SizedBox(height: 6),
            FilledButton(onPressed: busy ? null : submit, child: Text(busy ? 'Please wait...' : 'Log in')),
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const RegisterScreen())),
              child: const Text('Create an account'),
            ),
            if (useMock)
              const Padding(
                padding: EdgeInsets.only(top: 24),
                child: Text(
                  'Demo mode: any password works. Use an email containing "responder" to see the responder app; anything else opens the resident app.',
                  style: TextStyle(color: kMute, fontSize: 12),
                ),
              ),
          ]),
        ),
      );
}
