import 'package:dio/dio.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../theme.dart';

/// Shows a short snackbar message.
void showMsg(BuildContext context, String text) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// Turns any thrown object into a message safe to show to the user.
String errorText(Object e) {
  // A raw DioException (one that did not pass through Api._call) still has to
  // carry its cause, so it can be read on the phone.
  if (e is DioException) {
    final code = e.response?.statusCode;
    final hint = code != null ? 'status $code' : e.type.name;
    return 'Cannot reach the server. Check your internet connection. ($hint)';
  }
  final s = e.toString();
  if (s.contains('DioException')) return 'Cannot reach the server. Check your internet connection and try again.';
  return s;
}

class SectionTitle extends StatelessWidget {
  final String text;
  const SectionTitle(this.text, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 6),
        child: Text(text, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: kNavy)),
      );
}

class Field extends StatefulWidget {
  final String label;
  final TextEditingController? controller;

  /// When set, the field is treated as a confirmation field: as soon as the
  /// user types, a hint says whether it matches this other controller.
  final TextEditingController? matchController;
  final TextInputType? keyboard;
  final int maxLines;
  final bool obscure;
  final String? errorText;
  const Field(this.label,
      {super.key,
      this.controller,
      this.matchController,
      this.keyboard,
      this.maxLines = 1,
      this.obscure = false,
      this.errorText});

  @override
  State<Field> createState() => _FieldState();
}

class _FieldState extends State<Field> {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_refresh);
    widget.matchController?.addListener(_refresh);
  }

  @override
  void didUpdateWidget(covariant Field oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_refresh);
      widget.controller?.addListener(_refresh);
    }
    if (oldWidget.matchController != widget.matchController) {
      oldWidget.matchController?.removeListener(_refresh);
      widget.matchController?.addListener(_refresh);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_refresh);
    widget.matchController?.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final typed = widget.controller?.text ?? '';
    final showMatch = widget.matchController != null && typed.isNotEmpty;
    final matches = showMatch && typed == widget.matchController!.text;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: widget.controller,
            keyboardType: widget.keyboard,
            maxLines: widget.maxLines,
            obscureText: widget.obscure && !_visible,
            decoration: InputDecoration(
              labelText: widget.label,
              errorText: widget.errorText,
              suffixIcon: widget.obscure
                  ? IconButton(
                      tooltip: _visible ? 'Hide password' : 'Show password',
                      iconSize: 22,
                      // Keeps a comfortable 48x48 tap target.
                      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                      onPressed: () => setState(() => _visible = !_visible),
                      icon: Icon(_visible ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                    )
                  : null,
            ),
          ),
          if (showMatch)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 4),
              child: Text(
                matches ? 'Passwords match' : 'Passwords do not match',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: matches ? const Color(0xFF2E7D32) : Theme.of(context).colorScheme.error,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A tappable header that opens and closes its content (the dropdown sections).
class Dropdown extends StatelessWidget {
  final String title;
  final bool initiallyOpen;
  final List<Widget> children;
  const Dropdown({super.key, required this.title, required this.children, this.initiallyOpen = false});

  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.only(bottom: 10),
        child: ExpansionTile(
          initiallyExpanded: initiallyOpen,
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          children: children,
        ),
      );
}

String _cleanPhoneNumber(String? raw) {
  if (raw == null) return '';
  final t = raw.trim();
  if (t.isEmpty) return '';
  final buf = StringBuffer();
  for (var i = 0; i < t.length; i++) {
    final c = t[i];
    if (i == 0 && c == '+') {
      buf.write(c);
    } else if (RegExp(r'\d').hasMatch(c)) {
      buf.write(c);
    }
  }
  return buf.toString();
}

Future<void> callNumber(BuildContext context, String? number) async {
  final cleaned = _cleanPhoneNumber(number);
  if (cleaned.isEmpty) {
    showMsg(context, 'No phone number available');
    return;
  }
  final uri = Uri(scheme: 'tel', path: cleaned);
  try {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) {
      showMsg(context, 'Cannot open the dialer');
    }
  } catch (_) {
    if (context.mounted) showMsg(context, 'Cannot open the dialer');
  }
}

/// Explains that no new report was created because an active one already
/// exists, and offers to open that report in the Track screen.
Future<void> showDuplicateIncidentDialog(
  BuildContext context,
  IncidentSubmission submission, {
  VoidCallback? onTrackResponder,
}) {
  final incident = submission.incident;
  final status = submission.responderStatus ?? incident.status;
  final responder = submission.responder;
  final eta = submission.etaLabel;
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('A report is already active'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(submission.message ??
                'A responder team is already on the way to your area.'),
            const SizedBox(height: 12),
            _duplicateLine('Status', statusLabels[status] ?? status),
            if (responder != null && responder.trim().isNotEmpty)
              _duplicateLine('Responder', responder),
            if (eta != null) _duplicateLine('ETA', eta),
            _duplicateLine('Report', incident.referenceNo),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        FilledButton.icon(
          onPressed: () {
            Navigator.pop(ctx);
            onTrackResponder?.call();
          },
          icon: const Icon(Icons.track_changes, size: 18),
          label: const Text('Track responder'),
        ),
      ],
    ),
  );
}

Widget _duplicateLine(String label, String value) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        '$label: $value',
        style: const TextStyle(fontWeight: FontWeight.w600, color: kNavy),
      ),
    );
