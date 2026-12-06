import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../services/api.dart';
import '../../state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key});

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _current = TextEditingController();
  final _newPw = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;

  Future<void> _submit() async {
    final current = _current.text;
    final next = _newPw.text;
    final confirm = _confirm.text;
    if (current.isEmpty || next.isEmpty || confirm.isEmpty) {
      showMsg(context, 'Fill in all fields.');
      return;
    }
    if (next.length < 8) {
      showMsg(context, 'New password must be at least 8 characters.');
      return;
    }
    if (next != confirm) {
      showMsg(context, 'New passwords do not match.');
      return;
    }
    setState(() => _busy = true);
    try {
      await Api.instance.changePassword(
        currentPassword: current,
        newPassword: next,
      );
      if (!mounted) return;
      context.read<AuthState>().markPasswordChanged();
      showMsg(context, 'Password changed.');
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _current.dispose();
    _newPw.dispose();
    _confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Change password')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              const Text(
                'You must change your password before continuing.',
                style: TextStyle(color: kMute),
              ),
              const SizedBox(height: 24),
              Field('Current password', controller: _current, obscure: true),
              Field('New password', controller: _newPw, obscure: true),
              Field('Confirm new password', controller: _confirm, matchController: _newPw, obscure: true),
              const SizedBox(height: 6),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: Text(_busy ? 'Please wait...' : 'Change password'),
              ),
            ],
          ),
        ),
      );
}