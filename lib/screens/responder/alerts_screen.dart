import 'dart:async';
import 'dart:convert';

import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models.dart';
import '../../services/api.dart';
import '../../services/duty_sync.dart';
import '../../screens/advisories/advisories_screen.dart';
import '../../screens/auth/change_password_screen.dart';
import '../../services/location.dart';
import '../../state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';
import 'incident_detail.dart';
import 'pcr_screen.dart';
import 'live_alert.dart';

/// Responder home: duty status and the queue of incoming alerts.
/// While on duty it polls GET /responder/alerts every 5 seconds.
class ResponderShell extends StatefulWidget {
  const ResponderShell({super.key});
  @override
  State<ResponderShell> createState() => _ResponderShellState();
}

class _ResponderShellState extends State<ResponderShell>
    with WidgetsBindingObserver {
  static const pollInterval = Duration(seconds: 5);

  List<Incident> alerts = const [];
  bool loading = true;
  String? error;

  Timer? _poll;
  bool _busy = false;
  bool _alertOpen = false;
  bool _receivedData = false;
  final Set<int> _seen = {};
  final Set<int> _dismissed = {};
  List<Map<String, dynamic>> _pendingPcr = const [];

  /// The selected duty status: always the server-synced value (DutySync is
  /// updated by every poll, by duty_changed pushes and on app resume).
  String get duty => DutySync.instance.status;
  bool get _onDuty => DutySync.instance.onDuty;
  bool get _dutyLoading => DutySync.instance.requestInFlight;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final auth = context.read<AuthState>();
    // Show what we already know, then let the server confirm or correct it.
    DutySync.instance.seed(auth.user?.dutyStatus);
    DutySync.instance.addListener(_onDutyChanged);
    unawaited(DutySync.instance.restore(auth.user?.id));
    _fetch(seed: true);
    _loadPendingPcr();
    _poll = Timer.periodic(pollInterval, (_) => _fetch());
  }

  /// The duty status moved because of the server (poll, push or resume), not
  /// because of a tap on this phone.
  void _onDutyChanged() {
    if (!mounted) return;
    final notice = DutySync.instance.takeNotice();
    setState(() {});
    // Keep the signed-in profile in step so every screen sees the same value.
    unawaited(context.read<AuthState>().adoptDutyStatus(DutySync.instance.status));
    if (notice != null) showMsg(context, notice);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // Back in the foreground: pick up any duty change the admin made.
    unawaited(DutySync.instance.refresh());
    _fetch(seed: true);
  }

  Future<void> _loadPendingPcr() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('pending_pcr');
    var list = <Map<String, dynamic>>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        list = (jsonDecode(raw) as List<dynamic>)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      } catch (_) {
        list = <Map<String, dynamic>>[];
      }
    }
    // Validate each pending entry against the server. Drop entries that no
    // longer exist (404) or already have a submitted PCR. On network failure
    // keep the entry untouched.
    final kept = <Map<String, dynamic>>[];
    for (final p in list) {
      final id = (p['id'] as num?)?.toInt();
      if (id == null) {
        kept.add(p);
        continue;
      }
      if (prefs.getBool('pcr_submitted_$id') == true) {
        continue;
      }
      try {
        final inc = await Api.instance.getIncident(id);
        // Drop the entry once the server says a PCR already exists, or the
        // incident is no longer in a transportable/resolved state.
        if (inc.hasPcr) continue;
        if (inc.status != 'transported' && inc.status != 'resolved') continue;
        kept.add(p);
      } on ApiException catch (e) {
        if (e.statusCode == 404) {
          // gone: drop
        } else if (e.statusCode == null) {
          // no internet / network: keep
          kept.add(p);
        } else {
          // other server error: keep, try again later
          kept.add(p);
        }
      } catch (_) {
        kept.add(p);
      }
    }
    await prefs.setString('pending_pcr', jsonEncode(kept));
    if (mounted) setState(() => _pendingPcr = kept);
  }

  Future<void> _removePendingPcr(int id) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('pending_pcr');
    if (raw == null || raw.isEmpty) return;
    try {
      final list = (jsonDecode(raw) as List<dynamic>)
          .where((e) => !(e is Map && (e['id'] as num?)?.toInt() == id))
          .toList();
      await prefs.setString('pending_pcr', jsonEncode(list));
    } catch (_) {}
    if (mounted) {
      setState(() => _pendingPcr =
          _pendingPcr.where((p) => (p['id'] as num?)?.toInt() != id).toList());
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    DutySync.instance.removeListener(_onDutyChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _fetch({bool seed = false}) async {
    if (!mounted) return;
    if (_busy || _alertOpen) return;
    _busy = true;
    try {
      // Polled even while off duty: the server answers with an empty queue and
      // the duty status, which is how a re-enable from the admin is noticed
      // without restarting the app.
      final res = await Api.instance.getAlerts();
      if (!mounted) return;
      DutySync.instance.applyServer(res.dutyStatus, onDuty: res.onDuty);
      // Off duty means no incident popups or sounds, whatever the queue holds.
      final list = _onDuty ? res.alerts : const <Incident>[];
      final fresh = <Incident>[];
      for (final i in list) {
        if (_seen.add(i.id) && !seed && !_dismissed.contains(i.id)) fresh.add(i);
      }
      _receivedData = true;
      setState(() {
        alerts = list;
        loading = false;
        error = null;
      });
      if (_pendingPcr.isNotEmpty) unawaited(_loadPendingPcr());
      if (fresh.isNotEmpty && _onDuty) await _raiseAlarm(fresh.first);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        loading = false;
        if (!_receivedData) error = errorText(e);
      });
    } finally {
      _busy = false;
    }
  }

  Future<void> _raiseAlarm(Incident incident) async {
    _alertOpen = true;
    if (mounted) setState(() {});
    final result = await showGeneralDialog<AlertResult>(
      context: context,
      barrierDismissible: false,
      barrierLabel: 'Incoming alert',
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (_, _, _) => LiveAlert(incident: incident, distanceKm: _distanceKm(incident)),
      transitionBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
    );
    _alertOpen = false;
    if (!mounted) return;

    if (result == AlertResult.accepted) {
      // The server marks the accepted incident as dispatched; keep the local
      // copy in step so the detail screen starts live location sharing.
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => IncidentDetail(incident: incident.copyWith(status: 'dispatched')),
        ),
      );
      if (mounted) {
        _fetch(seed: true);
        _loadPendingPcr();
      }
    } else if (result == AlertResult.taken) {
      _dismissed.add(incident.id);
      setState(() => alerts = alerts.where((i) => i.id != incident.id).toList());
      showMsg(context, 'Another responder already accepted this incident.');
    } else {
      // Declined (or timed out): never alarm for the same incident again.
      _dismissed.add(incident.id);
    }
  }

  Future<double?> _distanceKm(Incident i) async {
    try {
      final p = await getPosition();
      return Geolocator.distanceBetween(p.latitude, p.longitude, i.latitude, i.longitude) / 1000;
    } catch (_) {
      return null;
    }
  }

  Future<void> setDuty(String v) async {
    final canonical = normalizeDutyStatus(v);
    if (canonical == null) return;
    if (canonical == duty) return;
    if (_dutyLoading) return;
    // Marked in flight so polls that answer mid-request cannot undo the tap.
    DutySync.instance.beginRequest();
    try {
      await Api.instance.setDuty(canonical);
      DutySync.instance.completeRequest(canonical);
      if (!mounted) return;
      if (_onDuty) _fetch(seed: true);
    } catch (e) {
      DutySync.instance.endRequest();
      if (!mounted) return;
      // Keep the previous selection; do not adopt a rejected status.
      showMsg(context, errorText(e));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('TABUK RESQ Responder'),
          actions: [
            IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: () async {
              await _fetch(seed: true);
              if (mounted) await _loadPendingPcr();
            }),
            IconButton(
              tooltip: 'Advisories',
              icon: const Icon(Icons.campaign),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const AdvisoriesScreen()),
              ),
            ),
            IconButton(
              tooltip: 'Change password',
              icon: const Icon(Icons.lock_reset),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const ChangePasswordScreen()),
              ),
            ),
            IconButton(tooltip: 'Log out', icon: const Icon(Icons.logout), onPressed: context.read<AuthState>().signOut),
          ],
        ),
        body: ListView(padding: const EdgeInsets.all(20), children: [
          Text('Hello, ${context.watch<AuthState>().user?.name ?? ''}',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: kNavy)),
          const SectionTitle('Duty status'),
          Row(children: [
            Expanded(
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: dutyAvailable, label: Text('Available')),
                  ButtonSegment(value: dutyOnMission, label: Text('On mission')),
                  ButtonSegment(value: dutyOffDuty, label: Text('Off duty')),
                ],
                selected: {duty},
                onSelectionChanged: _dutyLoading ? null : (s) => setDuty(s.first),
              ),
            ),
            if (_dutyLoading) ...[
              const SizedBox(width: 12),
              const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
            ],
          ]),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(children: [
              Icon(_onDuty ? Icons.podcasts : Icons.pause_circle_outline,
                  size: 16, color: _onDuty ? Colors.green.shade700 : kMute),
              const SizedBox(width: 6),
              Text(
                _onDuty ? 'Listening for new alerts (every 5 seconds)' : 'Off duty: alerts paused',
                style: TextStyle(fontSize: 12, color: _onDuty ? Colors.green.shade800 : kMute),
              ),
            ]),
          ),
          if (_pendingPcr.isNotEmpty) ...[
            const SectionTitle('Pending patient care reports'),
            for (final p in _pendingPcr)
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final narrow = constraints.maxWidth < 360;
                      final title = 'Fill PCR for ${p['referenceNo'] ?? 'incident #${p['id']}'}';
                      final typeLabel = accidentTypes[p['accidentType']?.toString() ?? ''] ??
                          (p['accidentType']?.toString() ?? 'Road accident');
                      String timeLabel = '';
                      final raw = p['createdAt']?.toString();
                      if (raw != null && raw.isNotEmpty) {
                        final dt = DateTime.tryParse(raw);
                        if (dt != null) {
                          final t = dt.toLocal();
                          timeLabel =
                              '${t.month}/${t.day}/${t.year} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
                        }
                      }
                      final subtitle = timeLabel.isEmpty
                          ? typeLabel
                          : '$typeLabel · $timeLabel';
                      final textCol = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title,
                              style: const TextStyle(fontWeight: FontWeight.w600, color: kNavy)),
                          const SizedBox(height: 2),
                          Text(subtitle, style: const TextStyle(fontSize: 12, color: kMute)),
                        ],
                      );
                      final button = FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 36),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          textStyle: const TextStyle(fontSize: 13),
                        ),
                        onPressed: () async {
                          final id = (p['id'] as num).toInt();
                          final nav = Navigator.of(context);
                          final messenger = ScaffoldMessenger.of(context);
                          try {
                            final inc = await Api.instance.getIncident(id);
                            if (!mounted) return;
                            // Validate against the server: drop the pending
                            // entry (and do not open the form) when a PCR
                            // already exists or the case is no longer
                            // transported/resolved.
                            if (inc.hasPcr ||
                                (inc.status != 'transported' && inc.status != 'resolved')) {
                              await _removePendingPcr(id);
                              if (mounted) await _loadPendingPcr();
                              return;
                            }
                            await nav.push(
                              MaterialPageRoute(builder: (_) => PcrScreen(incident: inc)),
                            );
                            if (mounted) _loadPendingPcr();
                          } catch (e) {
                            if (e is ApiException && e.statusCode == 404) {
                              await _removePendingPcr(id);
                              if (mounted) await _loadPendingPcr();
                            }
                            if (mounted) {
                              messenger.showSnackBar(SnackBar(content: Text(errorText(e))));
                            }
                          }
                        },
                        child: const Text('Fill PCR'),
                      );
                      if (narrow) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Icon(Icons.assignment_outlined, color: kRed),
                                const SizedBox(width: 10),
                                Expanded(child: textCol),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Align(alignment: Alignment.centerRight, child: button),
                          ],
                        );
                      }
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          const Icon(Icons.assignment_outlined, color: kRed),
                          const SizedBox(width: 10),
                          Expanded(child: textCol),
                          const SizedBox(width: 10),
                          button,
                        ],
                      );
                    },
                  ),
                ),
              ),
          ],
          const SectionTitle('Incoming road accident alerts'),
          if (loading)
            const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
          else if (error != null && alerts.isEmpty)
            Text(error!, style: const TextStyle(color: kRed))
          else if (alerts.isEmpty)
            const Text('No alerts right now.', style: TextStyle(color: kMute))
          else
            Column(children: [
              for (final i in alerts)
                _AlertCard(
                  i,
                  onTap: () async {
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => IncidentDetail(incident: i)));
                    if (mounted) {
                      _fetch(seed: true);
                      _loadPendingPcr();
                    }
                  },
                ),
            ]),
        ]),
      );
}

class _AlertCard extends StatelessWidget {
  final Incident i;
  final VoidCallback onTap;
  const _AlertCard(this.i, {required this.onTap});

  @override
  Widget build(BuildContext context) {
    final mins = DateTime.now().difference(i.createdAt).inMinutes;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(i.isSos ? 'SOS' : 'New',
                  style: TextStyle(fontWeight: FontWeight.w800, color: i.isSos ? kRed : Colors.orange.shade800)),
              Text('$mins min ago', style: const TextStyle(color: kMute, fontSize: 12)),
            ]),
            const SizedBox(height: 4),
            Text(accidentTypes[i.accidentType] ?? 'Road accident',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            Text(i.sceneLocation ?? '${i.latitude.toStringAsFixed(4)}, ${i.longitude.toStringAsFixed(4)}',
                style: const TextStyle(color: kMute)),
            if (i.severity != null)
              Text('Severity: ${severities[i.severity] ?? i.severity}', style: const TextStyle(color: kMute, fontSize: 13)),
          ]),
        ),
      ),
    );
  }
}
