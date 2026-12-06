import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../config.dart';
import '../../models.dart';
import '../../screens/advisories/advisories_screen.dart';
import '../../services/api.dart';
import '../../services/location.dart';
import '../../state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

class SosHome extends StatefulWidget {
  final VoidCallback onSent;
  final VoidCallback onReport;
  const SosHome({super.key, required this.onSent, required this.onReport});
  @override
  State<SosHome> createState() => _SosHomeState();
}

class _SosHomeState extends State<SosHome> {
  Timer? holdTimer;
  bool holding = false;
  bool sending = false;
  String? _locationStatus;
  String _idempotencyKey = '';
  Advisory? _banner;
  // Set after a duplicate answer: no new SOS for a short while afterwards.
  DateTime? _blockedUntil;
  Timer? _blockTimer;

  bool get _sosBlocked =>
      _blockedUntil != null && DateTime.now().isBefore(_blockedUntil!);

  @override
  void initState() {
    super.initState();
    _idempotencyKey = _newIdempotencyKey();
    _loadBanner();
  }

  Future<void> _loadBanner() async {
    try {
      final list = await Api.instance.getAdvisories();
      if (!mounted) return;
      Advisory? pick;
      for (final a in list) {
        if (a.severity == 'critical' || a.severity == 'warning') {
          pick = a;
          break;
        }
      }
      setState(() => _banner = pick);
    } catch (_) {}
  }

  void startHold() {
    if (sending || _sosBlocked) return;
    setState(() => holding = true);
    holdTimer = Timer(const Duration(seconds: 3), send);
  }

  void cancelHold() {
    holdTimer?.cancel();
    if (holding) setState(() => holding = false);
  }

  Future<void> send() async {
    if (sending) return;
    setState(() {
      holding = false;
      sending = true;
      _locationStatus = 'Getting your location…';
    });
    try {
      final pos = await getPosition(
        maxWait: const Duration(seconds: 25),
        onProgress: (acc) {
          if (!mounted) return;
          setState(() {
            _locationStatus =
                'Getting your location… ${acc.toStringAsFixed(0)} m';
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _locationStatus = 'Location found (accuracy ${pos.accuracy.toStringAsFixed(0)} m)';
      });
      final sub = await Api.instance.createIncident(
        lat: pos.latitude,
        lng: pos.longitude,
        isSos: true,
        accidentType: 'other',
        severity: 'life_threatening',
        story: 'SOS emergency button',
        idempotencyKey: _idempotencyKey,
        locationAccuracy: pos.accuracy,
      );
      if (!mounted) return;
      // Clear any older cached tracked incident, then track the one returned
      // by the server for THIS SOS (or the existing one on duplicate).
      final auth = context.read<AuthState>();
      auth.clearTrackedIncident();
      auth.setCurrent(sub.incident, verified: true);
      if (sub.duplicate) {
        // An active report already covers this citizen or this area. No SOS was
        // created, so nothing is queued and no key is used up.
        _blockDuplicate();
        setState(() {
          sending = false;
        });
        await showDuplicateIncidentDialog(
          context,
          sub,
          onTrackResponder: widget.onSent,
        );
        return;
      }
      _idempotencyKey = _newIdempotencyKey();
      showMsg(context, 'SOS sent, help is on the way');
      widget.onSent();
    } catch (e) {
      if (mounted) {
        setState(() {
          _locationStatus = null;
        });
        String detail;
        if (e is LocationException) {
          if (e.permissionOrService) {
            detail = e.message;
          } else {
            detail =
                'Could not get your location. Move near a window or outside, then tap and hold SOS again.';
          }
        } else if (e is TimeoutException) {
          detail =
              'Could not get your location. Move near a window or outside, then tap and hold SOS again.';
        } else {
          detail = errorText(e);
        }
        showMsg(context, 'SOS not sent: $detail');
      }
    } finally {
      if (mounted) {
        setState(() {
          sending = false;
        });
      }
    }
  }

  /// The server answered with an existing report, so the SOS button stays off
  /// for 30 seconds to stop a burst of duplicate alerts.
  void _blockDuplicate() {
    _blockTimer?.cancel();
    _blockedUntil = DateTime.now().add(const Duration(seconds: 30));
    _blockTimer = Timer(const Duration(seconds: 30), () {
      if (mounted) setState(() {});
    });
  }

  String _newIdempotencyKey() {
    final r = Random();
    final bytes = List<int>.generate(16, (_) => r.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final h = bytes.map(hex).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  @override
  void dispose() {
    holdTimer?.cancel();
    _blockTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();
    final user = auth.user;
    final name = user?.name ?? '';
    final current = auth.current;
    // Only show the banner for an incident the server has confirmed is active.
    final active = current != null &&
            auth.currentVerified &&
            current.status != 'resolved' &&
            current.status != 'cancelled'
        ? current
        : null;
    final blocked = _sosBlocked;
    return ListView(padding: const EdgeInsets.all(24), children: [
      if (active != null) _activeBanner(active),
      if (user != null && (user.pendingApproval || user.rejectedApproval))
        _approvalBanner(user.rejectedApproval),
      if (_banner != null) _advisoryBanner(_banner!),
      Text('Hello, $name', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kNavy)),
      const SizedBox(height: 6),
      const Text('Need rescue? Press and hold SOS for 3 seconds.', style: TextStyle(color: kMute)),
      const SizedBox(height: 32),
      Center(
                  child: GestureDetector(
          onTapDown: (sending || blocked) ? null : (_) => startHold(),
          onTapUp: (_) => cancelHold(),
          onTapCancel: cancelHold,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            width: holding ? 210 : 190,
            height: holding ? 210 : 190,
            decoration: BoxDecoration(
              color: blocked ? Colors.grey.shade400 : kRed,
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFFF6C9CF), width: 12),
            ),
            alignment: Alignment.center,
            child: sending
                ? const CircularProgressIndicator(color: Colors.white)
                : const Text('SOS', style: TextStyle(color: Colors.white, fontSize: 44, fontWeight: FontWeight.w800)),
          ),
        ),
      ),
      const SizedBox(height: 16),
      if (_locationStatus != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (sending)
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              Text(
                _locationStatus!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kMute),
              ),
            ],
          ),
        ),
      Text(
          holding
              ? 'Keep holding...'
              : blocked
                  ? 'Please wait a few seconds before pressing SOS again.'
                  : 'Your GPS location is sent with the alert.',
          textAlign: TextAlign.center, style: const TextStyle(color: kMute)),
      const SizedBox(height: 32),
      OutlinedButton.icon(
        onPressed: widget.onReport,
        icon: const Icon(Icons.car_crash),
        label: const Text('Report a road accident'),
      ),
      if (hotlineNumber.isNotEmpty) ...[
        const SizedBox(height: 10),
        OutlinedButton.icon(
                     onPressed: () => callNumber(context, hotlineNumber),
          icon: const Icon(Icons.phone),
          label: const Text('Call CDRMMO hotline'),
        ),
      ],
    ]);
  }

  /// The report the citizen is still being helped with, so the home screen
  /// never pretends nothing is happening.
  Widget _activeBanner(Incident i) => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFFFDE8EA),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: kRed),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Icon(Icons.notifications_active, color: kRed),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text(
                  'Help is on the way',
                  style: TextStyle(fontWeight: FontWeight.w800, color: kNavy, fontSize: 15),
                ),
                const SizedBox(height: 2),
                Text(
                  '${statusLabels[i.status] ?? i.status} · ${i.referenceNo}',
                  style: const TextStyle(fontSize: 12, color: kMute),
                ),
                if ((i.responderName ?? '').isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Responder: ${i.responderName}',
                    style: const TextStyle(fontSize: 12, color: kNavy),
                  ),
                ],
              ]),
            ),
          ]),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: widget.onSent,
              icon: const Icon(Icons.track_changes, size: 18),
              label: const Text('Track responder'),
            ),
          ),
        ]),
      );

  Widget _advisoryBanner(Advisory a) {
    final critical = a.severity == 'critical';
    final color = critical ? kRed : Colors.amber.shade700;
    final bg = critical ? const Color(0xFFFDECEC) : const Color(0xFFFFF6E5);
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color),
      ),
      child: InkWell(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => AdvisoryDetailScreen(advisory: a)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.campaign, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(a.title, style: TextStyle(fontWeight: FontWeight.w800, color: color, fontSize: 14)),
              const SizedBox(height: 2),
              Text(a.message, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: kNavy)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _approvalBanner(bool rejected) => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: rejected ? const Color(0xFFFDECEC) : const Color(0xFFFFF6E5),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: rejected ? kRed : const Color(0xFFE0A800)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(rejected ? Icons.error_outline : Icons.hourglass_top,
              color: rejected ? kRed : const Color(0xFFB07D00)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              rejected
                  ? 'Your responder application was not approved. Please contact the CDRRMO office.'
                  : 'Your responder application is waiting for admin approval.',
              style: const TextStyle(fontSize: 13, color: kNavy),
            ),
          ),
        ]),
      );
}
