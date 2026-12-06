import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../models.dart';
import '../../state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import 'otp_screen.dart';

class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});
  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final name = TextEditingController();
  final email = TextEditingController();
  final phone = TextEditingController();
  final pw = TextEditingController();
  final pw2 = TextEditingController();
  final responderId = TextEditingController();
  final agency = TextEditingController();
  String role = 'citizen';
  bool agree = false;
  bool busy = false;

  String? nameError;
  String? emailError;
  String? phoneError;
  String? pwError;
  String? pw2Error;
  String? responderIdError;
  String? agencyError;

  bool _validate() {
    nameError = null;
    emailError = null;
    phoneError = null;
    pwError = null;
    pw2Error = null;
    responderIdError = null;
    agencyError = null;

    final nameText = name.text.trim();
    final words = nameText.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.length < 2 || words.any((w) => !RegExp(r'^[A-Za-z]+$').hasMatch(w))) {
      nameError = 'Name must have at least two words with letters only.';
    }

    final emailText = email.text.trim();
    if (!RegExp(r'^[A-Za-z0-9._%+-]+@gmail\.com$').hasMatch(emailText)) {
      emailError = 'Email must be a Gmail address (@gmail.com).';
    }

    final phoneText = phone.text.trim();
    if (!RegExp(r'^(09\d{9}|\+639\d{9}|639\d{9})$').hasMatch(phoneText)) {
      phoneError = 'Phone must be a Philippine mobile number (09xxxxxxxxx).';
    }

    if (pw.text.length < 8) {
      pwError = 'Password must be at least 8 characters.';
    }
    if (pw.text != pw2.text) {
      pw2Error = 'Passwords do not match.';
    }

    if (role == 'responder') {
      if (responderId.text.trim().isEmpty) {
        responderIdError = 'Responder ID number is required.';
      }
      if (agency.text.trim().isEmpty) {
        agencyError = 'Agency / team is required.';
      }
    }

    setState(() {});
    return nameError == null &&
        emailError == null &&
        phoneError == null &&
        pwError == null &&
        pw2Error == null &&
        responderIdError == null &&
        agencyError == null;
  }

  Future<void> submit() async {
    if (!agree) {
      showMsg(context, 'Please agree to the data privacy notice.');
      return;
    }
    if (!_validate()) return;

    final isResponder = role == 'responder';
    setState(() => busy = true);
    try {
      await context.read<AuthState>().requestRegisterOtp(
            name: name.text.trim(),
            email: email.text.trim(),
            phone: phone.text.trim(),
            password: pw.text,
            passwordConfirmation: pw2.text,
            role: role,
            responderIdNumber: isResponder ? responderId.text.trim() : null,
            responderAgency: isResponder ? agency.text.trim() : null,
          );
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => OtpScreen(email: email.text.trim())),
      );
    } catch (e) {
      if (mounted) {
        final ex = e is ApiException ? e : null;
        if (ex != null && ex.errors != null) {
          // Map server field errors to inline fields.
          final errs = ex.errors!;
          if (errs.containsKey('name')) nameError = '${errs['name'] is List ? errs['name'].first : errs['name']}';
          if (errs.containsKey('email')) emailError = '${errs['email'] is List ? errs['email'].first : errs['email']}';
          if (errs.containsKey('phone')) phoneError = '${errs['phone'] is List ? errs['phone'].first : errs['phone']}';
          if (errs.containsKey('password')) pwError = '${errs['password'] is List ? errs['password'].first : errs['password']}';
          if (errs.containsKey('password_confirmation')) pw2Error = '${errs['password_confirmation'] is List ? errs['password_confirmation'].first : errs['password_confirmation']}';
          if (errs.containsKey('responder_id_number')) responderIdError = '${errs['responder_id_number'] is List ? errs['responder_id_number'].first : errs['responder_id_number']}';
          if (errs.containsKey('responder_agency')) agencyError = '${errs['responder_agency'] is List ? errs['responder_agency'].first : errs['responder_agency']}';
          setState(() {});
        }
        showMsg(context, errorText(e));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    name.dispose();
    email.dispose();
    phone.dispose();
    pw.dispose();
    pw2.dispose();
    responderId.dispose();
    agency.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Create account')),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          const Text('I am registering as',
              style: TextStyle(fontWeight: FontWeight.w700, color: kNavy)),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'citizen', label: Text('Citizen'), icon: Icon(Icons.person_outline)),
              ButtonSegment(value: 'responder', label: Text('Responder'), icon: Icon(Icons.health_and_safety_outlined)),
            ],
            selected: {role},
            onSelectionChanged: (s) => setState(() => role = s.first),
          ),
          if (role == 'responder') ...[
            const SizedBox(height: 12),
            Field('Responder ID number', controller: responderId, errorText: responderIdError),
            Field('Agency / team', controller: agency, errorText: agencyError),
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF6E5),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFE0A800)),
              ),
              child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.hourglass_top, size: 18, color: Color(0xFFB07D00)),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Responder accounts must be approved by the CDRRMO admin. '
                    'Until then you can use the app as a citizen.',
                    style: TextStyle(fontSize: 12, color: kNavy),
                  ),
                ),
              ]),
            ),
          ],
          const SizedBox(height: 6),
          Field('Full name', controller: name, errorText: nameError),
          Field('Email', controller: email, keyboard: TextInputType.emailAddress, errorText: emailError),
          Field('Mobile number', controller: phone, keyboard: TextInputType.phone, errorText: phoneError),
          Field('Password (8 or more characters)', controller: pw, obscure: true, errorText: pwError),
          Field('Confirm password', controller: pw2, matchController: pw, obscure: true, errorText: pw2Error),
          CheckboxListTile(
            value: agree,
            onChanged: (v) => setState(() => agree = v ?? false),
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
            title: const Text('I agree to the handling of my data under the Data Privacy Act (RA 10173).',
                style: TextStyle(fontSize: 13)),
          ),
          const SizedBox(height: 8),
          FilledButton(onPressed: busy ? null : submit, child: Text(busy ? 'Please wait...' : 'Create account')),
        ]),
      );
}
