import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../config.dart';
import '../../models.dart';
import '../../services/api.dart';
import '../../services/distance_display.dart';
import '../../services/route_service.dart';
import '../../state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

/// The citizen's live view of an accepted report. It follows the responder on
/// the same OpenStreetMap map as the responder's Navigation screen. No API key
/// and no external map app is involved.
class TrackScreen extends StatefulWidget {
  final VoidCallback? onGoToSos;
  const TrackScreen({super.key, this.onGoToSos});
  @override
  State<TrackScreen> createState() => _TrackScreenState();
}

class _TrackScreenState extends State<TrackScreen> {
  Timer? timer;
  bool _offline = false;
  int? _lastTrackedId;

  final MapController _mapCtrl = MapController();
  bool _mapReady = false;
  bool _follow = true;
  // The current zoom, so a programmatic move never zooms out past [minZoom].
  double _zoom = 15;

  List<LatLng> _route = const [];
  double? _routeMeters;
  double? _routeSeconds;
  String? _routeKey;
  DateTime? _routeAt;
  int _routeSeq = 0;
  bool _routeLoading = false;

  @override
  void initState() {
    super.initState();
    context.read<AuthState>().addListener(_onAuthChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => refresh());
    // Refresh every 5 seconds. Real-time push can replace this later.
    timer = Timer.periodic(trackRefreshInterval, (_) => refresh());
  }

  void _onAuthChanged() {
    final c = context.read<AuthState>().current;
    final id = context.read<AuthState>().trackedIncidentId;
    // If the tracked incident changed (e.g. a new SOS/report), refresh now so
    // the pin moves to the new incident instead of staying on the old one.
    final changed = id != null && id != _lastTrackedId;
    _lastTrackedId = id;
    if (changed) {
      // New incident: drop the old route so the map doesn't show stale polyline.
      _route = const [];
      _routeKey = null;
      _routeAt = null;
    }
    final finished = c != null && (c.status == 'resolved' || c.status == 'cancelled');
    if ((c == null && id == null) || finished) {
      // Nothing left to poll. A cancelled report is dropped; a resolved one
      // stays on screen so its hospital and disposition are still readable.
      _stopPolling();
      if (mounted) setState(() {});
      return;
    }
    if (timer == null) {
      timer = Timer.periodic(trackRefreshInterval, (_) => refresh());
      unawaited(refresh());
    } else if (changed) {
      unawaited(refresh());
    }
  }

  void _stopPolling() {
    timer?.cancel();
    timer = null;
  }

  Future<void> refresh() async {
    final auth = context.read<AuthState>();
    final c = auth.current;
    final id = c?.id ?? auth.trackedIncidentId;
    if (id == null) return;
    // A cancelled report is dropped.
    if (c != null && c.status == 'cancelled') {
      auth.clearTrackedIncident();
      if (mounted) setState(() => _offline = false);
      return;
    }
    // A resolved case stays readable for its reporter (the server still serves
    // it), so the hospital and disposition remain on screen; only live polling
    // stops.
    if (c != null && c.status == 'resolved') {
      _stopPolling();
      if (mounted) setState(() => _offline = false);
      return;
    }
    try {
      final next = await Api.instance.getIncident(id);
      if (!mounted) return;
      if (next.status == 'cancelled') {
        auth.clearTrackedIncident();
        if (mounted) setState(() => _offline = false);
        return;
      }
      if (next.status == 'resolved') {
        auth.setCurrent(next, verified: true);
        _stopPolling();
        if (mounted) setState(() => _offline = false);
        return;
      }
      auth.setCurrent(next, verified: true);
      if (mounted) setState(() => _offline = false);
      _syncCamera(next);
      unawaited(_syncRoute(next));
    } on ApiException catch (e) {
      if (!mounted) return;
      // Deleted or not ours: drop the stale cached report.
      if (e.statusCode == 404 || e.statusCode == 403) {
        auth.clearTrackedIncident();
        setState(() => _offline = false);
        return;
      }
      // No internet / other failure: keep cached data, mark offline.
      setState(() => _offline = true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _offline = true);
    }
  }

  LatLng? _responderPoint(Incident i) =>
      i.responderLatitude != null && i.responderLongitude != null
          ? LatLng(i.responderLatitude!, i.responderLongitude!)
          : null;

  LatLng? _hospitalPoint(Incident i) =>
      i.hospitalLatitude != null && i.hospitalLongitude != null
          ? LatLng(i.hospitalLatitude!, i.hospitalLongitude!)
          : null;

  LatLng _destination(Incident i) {
    if (i.status == 'transported') {
      final hospital = _hospitalPoint(i);
      if (hospital != null) return hospital;
    }
    return LatLng(i.latitude, i.longitude);
  }

  /// Free OpenStreetMap tiles: no key and no quota account needed.
  static Widget get _tileLayer => TileLayer(
        urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        userAgentPackageName: 'com.example.cdrrmo_app',
      );

  /// The responder as a blue dot with a heading arrow, rotated to the direction
  /// of travel the server last reported.
  Widget _responderMarker(double? heading) {
    final badge = Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        color: const Color(0xFF1D4ED8),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 3),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 3)],
      ),
      child: const Icon(Icons.navigation, size: 16, color: Colors.white),
    );
    if (heading == null) return badge;
    return Transform.rotate(angle: heading * math.pi / 180, child: badge);
  }

  /// Moves the map to [target], never zooming out below [minZoom].
  void _moveCamera(LatLng target, {double minZoom = 15}) {
    if (!_mapReady) return;
    _mapCtrl.move(target, _zoom < minZoom ? minZoom : _zoom);
  }

  void _syncCamera(Incident i) {
    if (!_follow) return;
    final target = _responderPoint(i) ?? LatLng(i.latitude, i.longitude);
    _moveCamera(target);
  }

  Future<void> _syncRoute(Incident i) async {
    final from = _responderPoint(i);
    if (from == null || _routeLoading) return;
    final to = _destination(i);
    final key = '${from.latitude.toStringAsFixed(4)},${from.longitude.toStringAsFixed(4)}'
        '>${to.latitude.toStringAsFixed(4)},${to.longitude.toStringAsFixed(4)}';
    final now = DateTime.now();
    // At least 10 seconds between any two routing requests.
    if (_routeAt != null && now.difference(_routeAt!) < const Duration(seconds: 10)) {
      return;
    }
    // Reuse the current route for 20-30s unless the responder has drifted more
    // than ~50 m off it, in which case recalculate immediately.
    if (_routeKey == key &&
        _routeAt != null &&
        now.difference(_routeAt!) < const Duration(seconds: 25) &&
        !_offRoute(from)) {
      return;
    }

    final seq = ++_routeSeq;
    setState(() => _routeLoading = true);
    try {
      final route = await RouteService.driving(from, to);
      if (!mounted || seq != _routeSeq) return;
      setState(() {
        _route = route.points;
        _routeMeters = route.distanceMeters;
        _routeSeconds = route.durationSeconds;
        _routeKey = key;
        _routeAt = DateTime.now();
        _routeLoading = false;
      });
    } catch (_) {
      if (!mounted || seq != _routeSeq) return;
      // Reuse the last route when the request fails or there is no internet.
      setState(() {
        _routeKey = key;
        _routeAt = DateTime.now();
        _routeLoading = false;
      });
    }
  }

  void _recenter() {
    final i = context.read<AuthState>().current;
    if (i == null) return;
    setState(() => _follow = true);
    final target = _responderPoint(i) ?? LatLng(i.latitude, i.longitude);
    _moveCamera(target, minZoom: 16);
  }

  bool _fresh(Incident i) {
    final at = i.responderLocationAt;
    return at != null && DateTime.now().difference(at).inSeconds <= 30;
  }

  bool _offRoute(LatLng me) {
    if (_route.isEmpty) return true;
    for (final p in _route) {
      final d = Geolocator.distanceBetween(me.latitude, me.longitude, p.latitude, p.longitude);
      if (d <= 50) return false;
    }
    return true;
  }

  double? _straightMeters(LatLng? from, LatLng to) {
    if (from == null) return null;
    return Geolocator.distanceBetween(
      from.latitude,
      from.longitude,
      to.latitude,
      to.longitude,
    );
  }


  String _lastSeenText(DateTime? at) {
    if (at == null) return 'waiting for the first position';
    final secs = DateTime.now().difference(at).inSeconds;
    if (secs < 10) return 'updated just now';
    if (secs < 60) return 'updated ${secs}s ago';
    return 'updated ${secs ~/ 60} min ago';
  }

  @override
  void dispose() {
    context.read<AuthState>().removeListener(_onAuthChanged);
    timer?.cancel();
    _mapCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i = context.watch<AuthState>().current;
    if (i == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'No active report',
                textAlign: TextAlign.center,
                style: TextStyle(color: kMute, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                'Send an SOS or a report and its progress will show here.',
                textAlign: TextAlign.center,
                style: TextStyle(color: kMute),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: widget.onGoToSos,
                icon: const Icon(Icons.sos),
                label: const Text('Go to SOS'),
              ),
            ],
          ),
        ),
      );
    }

    final incidentPoint = LatLng(i.latitude, i.longitude);
    final responder = _responderPoint(i);
    final transporting = i.status == 'transported';
    final hospital = transporting ? _hospitalPoint(i) : null;
    final destination = _destination(i);
    final line = _route.isNotEmpty
        ? _route
        : (responder == null ? const <LatLng>[] : <LatLng>[responder, destination]);
    // The direct distance wins while the responder is close, so road snapping
    // never inflates it; the OSRM distance is used once they are far apart.
    final reading = DistanceDisplay.resolve(
      straightMeters: _straightMeters(responder, destination),
      routeMeters: _routeMeters,
      routeSeconds: _routeSeconds,
      speed: i.responderSpeed,
      locationAccuracy: transporting ? null : i.locationAccuracy,
      atLabel: transporting ? 'At the hospital' : 'At the incident location',
    );
    final waiting = !i.hasResponder;
    final stale = i.hasResponder && !_fresh(i);
    // The "transported" step is no longer part of the citizen progress list,
    // but an older incident may still carry that status: map it to the
    // "on scene" step so it renders correctly.
    final resolved = i.status == 'resolved';
    final progressSteps = statusSteps.where((s) => s != 'transported').toList();
    final displayStatus = i.status == 'transported' ? 'on_scene' : i.status;
    final idx = progressSteps.indexOf(displayStatus);

    return ListView(padding: const EdgeInsets.all(16), children: [
      if (_offline)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF4E5),
            borderRadius: BorderRadius.circular(10),
          ),
          child: const Row(children: [
            Icon(Icons.cloud_off, color: Color(0xFFB45309), size: 18),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Offline: showing last known status',
                style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF92400E)),
              ),
            ),
          ]),
        ),
      Row(children: [
        Expanded(
          child: Text(
            'Report ${i.referenceNo}',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: kNavy),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: const Color(0xFFFDE8EA),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            statusLabels[i.status] ?? i.status,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kRed),
          ),
        ),
      ]),
      const SizedBox(height: 12),
      SizedBox(
        height: 300,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: FlutterMap(
            mapController: _mapCtrl,
            options: MapOptions(
              initialCenter: responder ?? incidentPoint,
              initialZoom: 15,
              // Keep north up: no map rotation.
              interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
              ),
              onMapReady: () => _mapReady = true,
              onPositionChanged: (camera, hasGesture) {
                _zoom = camera.zoom;
                // A real pan by the user stops the camera following the responder.
                if (hasGesture && _follow) setState(() => _follow = false);
              },
            ),
            children: [
              _tileLayer,
              if (line.length >= 2)
                PolylineLayer(polylines: [
                  // White halo under the red line keeps the route readable.
                  Polyline(points: line, color: Colors.white, strokeWidth: 8),
                  Polyline(points: line, color: kRed, strokeWidth: 5),
                ]),
              // Short dashed connector from the road-snapped route end to the
              // exact incident pin, so the pin and the route stay connected.
              if (_route.isNotEmpty &&
                  (_route.last.latitude != destination.latitude ||
                      _route.last.longitude != destination.longitude))
                PolylineLayer(polylines: [
                  Polyline(
                    points: [_route.last, destination],
                    color: kRed,
                    strokeWidth: 3,
                    pattern: StrokePattern.dashed(segments: const [6, 4]),
                  ),
                ]),
              MarkerLayer(markers: [
                // Incident pin: the exact server coordinates, pin tip on the point.
                Marker(
                  point: incidentPoint,
                  width: 44,
                  height: 44,
                  alignment: Alignment.topCenter,
                  child: Icon(
                    Icons.location_pin,
                    size: 44,
                    color: transporting ? Colors.purple.shade700 : kRed,
                  ),
                ),
                if (hospital != null)
                  Marker(
                    point: hospital,
                    width: 40,
                    height: 40,
                    alignment: Alignment.topCenter,
                    child: Icon(Icons.local_hospital,
                        size: 36, color: Colors.green.shade700),
                  ),
                // Responder: latest coordinates the server reported.
                if (responder != null)
                  Marker(
                    point: responder,
                    width: 34,
                    height: 34,
                    child: _responderMarker(i.responderHeading),
                  ),
              ]),
              ExpandableAttributionLayer(
                expandedBuilder: (context) => const Text(
                  '© OpenStreetMap contributors',
                  style: TextStyle(fontSize: 11, color: Colors.black87),
                ),
              ),
            ],
          ),
        ),
      ),
      Align(
        alignment: Alignment.centerRight,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (_routeLoading)
            const Padding(
              padding: EdgeInsets.only(right: 6),
              child: Text('Updating route...', style: TextStyle(fontSize: 11, color: kMute)),
            ),
          TextButton.icon(
            onPressed: _recenter,
            icon: const Icon(Icons.my_location, size: 18),
            label: Text(_follow ? 'Following responder' : 'Recenter'),
          ),
        ]),
      ),
      if (resolved)
        _resolvedCard(i)
      else
        _statusCard(i, reading, waiting: waiting, stale: stale),
      if (i.casualtiesCount != null) _casualtiesCard(i),
      if ((i.hospitalName ?? '').trim().isNotEmpty ||
          (i.hospitalAddress ?? '').trim().isNotEmpty ||
          (i.disposition ?? '').trim().isNotEmpty)
        _hospitalCard(i),
      if (hotlineNumber.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: OutlinedButton.icon(
            onPressed: () => callNumber(context, hotlineNumber),
            icon: const Icon(Icons.phone),
            label: const Text('Call CDRMMO hotline'),
          ),
        ),
      const SectionTitle('Progress'),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(children: [
            for (var s = 0; s < progressSteps.length; s++)
              ListTile(
                dense: true,
                leading: Icon(
                  s < idx ? Icons.check_circle : (s == idx ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                  color: s <= idx ? kRed : Colors.grey,
                ),
                title: Text(
                  statusLabels[progressSteps[s]]!,
                  style: TextStyle(
                    fontWeight: s == idx ? FontWeight.w700 : FontWeight.w400,
                    color: s > idx ? kMute : kNavy,
                  ),
                ),
              ),
          ]),
        ),
      ),
    ]);
  }

  Widget _statusCard(
    Incident i,
    DistanceDisplay? reading, {
    required bool waiting,
    required bool stale,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 6)],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (waiting) ...[
          Row(children: [
            const Icon(Icons.hourglass_top, color: kRed),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Waiting for a responder to accept',
                style: TextStyle(fontWeight: FontWeight.w700, color: kNavy),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          const Text(
            'The live position appears here as soon as a responder accepts this report.',
            style: TextStyle(fontSize: 12, color: kMute),
          ),
        ] else ...[
          Row(children: [
            const CircleAvatar(
              backgroundColor: Color(0xFFE8EEFB),
              child: Icon(Icons.medical_services, color: Color(0xFF1D4ED8)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  i.responderName ?? 'Responder',
                  style: const TextStyle(fontWeight: FontWeight.w800, color: kNavy),
                ),
                Text(
                  statusLabels[i.status] ?? i.status,
                  style: const TextStyle(fontSize: 12, color: kMute),
                ),
              ]),
            ),
            if ((i.responderPhone ?? '').isNotEmpty)
              IconButton.filledTonal(
                tooltip: 'Call responder',
                onPressed: () => callNumber(context, i.responderPhone),
                icon: const Icon(Icons.phone),
              ),
          ]),
          const SizedBox(height: 10),
          if (stale)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF4E5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(children: [
                const Icon(Icons.location_off, color: Color(0xFFB45309), size: 18),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Responder location is not updating',
                    style: TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF92400E)),
                  ),
                ),
              ]),
            )
          else
            Row(children: [
              Icon(Icons.circle, size: 10, color: Colors.green.shade600),
              const SizedBox(width: 6),
              Text(
                'Live · ${_lastSeenText(i.responderLocationAt)}',
                style: const TextStyle(fontSize: 12, color: kMute),
              ),
            ]),
          const SizedBox(height: 10),
          if (i.status == 'on_scene' &&
              reading != null &&
              !reading.atLocation &&
              reading.meters > 100)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF4E5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(children: [
                const Icon(Icons.warning_amber, color: Color(0xFFB45309), size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Responder is still ${reading.distanceLabel} from the incident',
                    style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF92400E)),
                  ),
                ),
              ]),
            ),
          Row(children: [
            Expanded(
              child: _metric(
                Icons.straighten,
                'Distance',
                reading?.distanceLabel ?? '—',
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _metric(
                Icons.schedule,
                'ETA',
                reading?.etaLabel ?? '—',
              ),
            ),
          ]),
          const SizedBox(height: 8),
          Text(
            i.status == 'transported'
                ? 'To ${i.hospitalName ?? 'the hospital'}'
                : 'To the incident location',
            style: const TextStyle(fontSize: 12, color: kMute),
          ),
        ],
      ]),
    );
  }

  /// The receiving hospital and the server's disposition sentence, shown to
  /// the reporter as soon as a hospital has been assigned.
  Widget _hospitalCard(Incident i) {
    final name = (i.hospitalName ?? '').trim();
    final address = (i.hospitalAddress ?? '').trim();
    final disposition = (i.disposition ?? '').trim();
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 6)],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Row(children: [
          Icon(Icons.local_hospital_outlined, color: kRed),
          SizedBox(width: 8),
          Text(
            'Hospital',
            style: TextStyle(fontWeight: FontWeight.w800, color: kNavy),
          ),
        ]),
        if (name.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            name,
            style: const TextStyle(fontWeight: FontWeight.w700, color: kNavy),
          ),
        ],
        if (address.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(address, style: const TextStyle(fontSize: 12, color: kMute)),
        ],
        if (disposition.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(disposition, style: const TextStyle(color: kNavy)),
        ],
      ]),
    );
  }

  Widget _casualtiesCard(Incident i) => Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 6)],
        ),
        child: Row(children: [
          const Icon(Icons.groups_outlined, color: kMute),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Casualties reported',
              style: TextStyle(color: kNavy, fontWeight: FontWeight.w600),
            ),
          ),
          Text(
            '${i.casualtiesCount}',
            style: const TextStyle(fontWeight: FontWeight.w800, color: kNavy),
          ),
        ]),
      );

  /// A closed case stays on this screen instead of vanishing, so the reporter
  /// can still see where the patient went.
  Widget _resolvedCard(Incident i) {
    final disposition = (i.disposition ?? '').trim();
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFE9F6EE),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.green.shade300),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.check_circle, color: Colors.green.shade700),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              'This case is closed',
              style: TextStyle(
                  fontWeight: FontWeight.w800, color: Colors.green.shade900),
            ),
            const SizedBox(height: 2),
            Text(
              disposition.isEmpty
                  ? 'The response team has completed this case.'
                  : disposition,
              style: const TextStyle(fontSize: 12, color: kNavy),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _metric(IconData icon, String label, String value) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFFF4F6FA),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(children: [
          Icon(icon, size: 16, color: kMute),
          const SizedBox(width: 6),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 10, color: kMute)),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w700, color: kNavy)),
          ]),
        ]),
      );
}

