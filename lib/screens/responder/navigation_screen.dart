import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import '../../models.dart';
import '../../services/distance_display.dart';
import '../../services/responder_tracker.dart';
import '../../services/route_service.dart';
import '../../theme.dart';

/// In-app navigation map on free OpenStreetMap tiles (no API key). Shows the
/// responder, the destination and the driving route from OSRM. It never opens
/// Google Maps or another external map app.
class NavigationScreen extends StatefulWidget {
  final Incident incident;
  final ValueListenable<String> status;

  /// The hospital chosen for the transport phase, if any.
  final ValueListenable<Map<String, Object>?> hospital;

  const NavigationScreen({
    super.key,
    required this.incident,
    required this.status,
    required this.hospital,
  });

  @override
  State<NavigationScreen> createState() => _NavigationScreenState();
}

class _NavigationScreenState extends State<NavigationScreen> {
  static const _offRouteMeters = 50.0;

  final MapController _mapCtrl = MapController();
  bool _mapReady = false;
  StreamSubscription<Position>? _posSub;

  LatLng? _me;
  double? _heading;
  // The phone's own GPS accuracy and speed, from the latest fix.
  double? _accuracy;
  double? _speed;
  late LatLng _dest = _destination();
  bool _follow = true;
  double _zoom = 16;

  List<LatLng> _route = const [];
  double? _distanceMeters;
  double? _durationSeconds;
  bool _loading = false;
  String? _routeError;
  String? _gpsError;

  DateTime? _lastAttempt;
  int _fetchSeq = 0;

  @override
  void initState() {
    super.initState();
    widget.status.addListener(_onTargetChanged);
    widget.hospital.addListener(_onTargetChanged);
    final last = ResponderLocationTracker.instance.lastPosition;
    if (last != null) _me = LatLng(last.latitude, last.longitude);
    unawaited(_startGps());
  }

  LatLng _destination() {
    final h = widget.hospital.value;
    if (widget.status.value == 'transported' && h != null) {
      final lat = _asDouble(h['lat'] ?? h['latitude'] ?? h['location_lat'] ?? h['location_latitude']);
      final lng = _asDouble(h['lng'] ?? h['longitude'] ?? h['location_lng'] ?? h['location_longitude']);
      if (lat != null && lng != null) return LatLng(lat, lng);
    }
    return LatLng(widget.incident.latitude, widget.incident.longitude);
  }

  void _onTargetChanged() {
    final next = _destination();
    if (next.latitude == _dest.latitude && next.longitude == _dest.longitude) {
      setState(() {}); // status changed, pin did not move
      return;
    }
    _fetchSeq++; // ignore a route still loading for the old destination
    setState(() {
      _dest = next;
      _route = const [];
      _distanceMeters = null;
      _durationSeconds = null;
      _routeError = null;
      _loading = false;
    });
    _lastAttempt = null;
    final me = _me;
    if (me != null) unawaited(_fetchRoute(me, next));
  }

  Future<void> _startGps() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted) {
          setState(() => _gpsError = 'Please turn on location (GPS) to see yourself on the map.');
        }
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied || permission == LocationPermission.deniedForever) {
        if (mounted) {
          setState(() => _gpsError = 'Location permission is needed to show your position.');
        }
        return;
      }
      _posSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 5,
        ),
      ).listen(_onPosition, onError: (Object _) {});
      final me = _me;
      if (me != null) unawaited(_fetchRoute(me, _dest));
    } catch (_) {
      if (mounted) setState(() => _gpsError = 'Cannot read your GPS position.');
    }
  }

  void _onPosition(Position p) {
    if (!mounted) return;
    final me = LatLng(p.latitude, p.longitude);
    final first = _me == null;
    setState(() {
      _me = me;
      // Position.heading is degrees clockwise from north, or -1 if unknown.
      if (p.heading >= 0) _heading = p.heading;
      _accuracy = p.accuracy >= 0 ? p.accuracy : null;
      _speed = p.speed >= 0 ? p.speed : null;
      _gpsError = null;
    });
    if (_follow) _moveCamera(me);
    if (first || _route.isEmpty) {
      unawaited(_fetchRoute(me, _dest));
    } else if (_offRoute(me)) {
      unawaited(_fetchRoute(me, _dest));
    } else if (_lastAttempt == null ||
        DateTime.now().difference(_lastAttempt!) >= const Duration(seconds: 25)) {
      unawaited(_fetchRoute(me, _dest));
    }
  }

  bool _offRoute(LatLng me) {
    if (_route.isEmpty) return true;
    for (final p in _route) {
      final d = Geolocator.distanceBetween(me.latitude, me.longitude, p.latitude, p.longitude);
      if (d <= _offRouteMeters) return false;
    }
    return true;
  }

  Future<void> _fetchRoute(LatLng from, LatLng to) async {
    if (_loading) return;
    final now = DateTime.now();
    final last = _lastAttempt;
    if (last != null && now.difference(last) < const Duration(seconds: 10)) return;
    _lastAttempt = now;
    final id = ++_fetchSeq;
    setState(() => _loading = true);
    try {
      final route = await RouteService.driving(from, to);
      if (!mounted || id != _fetchSeq) return;
      setState(() {
        _route = route.points;
        _distanceMeters = route.distanceMeters;
        _durationSeconds = route.durationSeconds;
        _routeError = null;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || id != _fetchSeq) return;
      setState(() {
        if (_route.isEmpty) {
          _routeError = 'No internet or the route service is unavailable. '
              'Showing a straight line to the destination.';
        } else {
          _routeError = 'Route unavailable; using the last route.';
        }
        _loading = false;
      });
    }
  }

  /// Free OpenStreetMap tiles: no key and no quota account needed.
  static Widget get _tileLayer => TileLayer(
        urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        userAgentPackageName: 'com.example.cdrrmo_app',
      );

  /// Blue location badge, rotated to the direction of travel.
  Widget _meMarker() {
    final badge = Container(
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: const Color(0xFF1D4ED8),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 3),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 3)],
      ),
      child: const Icon(Icons.navigation, size: 17, color: Colors.white),
    );
    final heading = _heading;
    if (heading == null) return badge;
    return Transform.rotate(angle: heading * math.pi / 180, child: badge);
  }

  /// Moves the map to [target], never zooming out below [minZoom].
  void _moveCamera(LatLng target, {double minZoom = 16}) {
    if (!_mapReady) return;
    _mapCtrl.move(target, _zoom < minZoom ? minZoom : _zoom);
  }

  void _recenter() {
    final me = _me;
    setState(() => _follow = true);
    if (me != null) _moveCamera(me);
  }

  @override
  void dispose() {
    widget.status.removeListener(_onTargetChanged);
    widget.hospital.removeListener(_onTargetChanged);
    _posSub?.cancel();
    _mapCtrl.dispose();
    super.dispose();
  }

  String get _destinationLabel {
    final h = widget.hospital.value;
    if (widget.status.value == 'transported' && h != null) return h['name'] as String;
    return 'Incident ${widget.incident.referenceNo}';
  }

  /// The distance to show: the direct distance while the two points are close,
  /// the OSRM route distance once they are far apart.
  DistanceDisplay? _distanceDisplay(LatLng? me, bool toHospital) {
    if (me == null) return null;
    final dest = _dest;
    final straight = Geolocator.distanceBetween(
      me.latitude,
      me.longitude,
      dest.latitude,
      dest.longitude,
    );
    return DistanceDisplay.resolve(
      straightMeters: straight,
      routeMeters: _distanceMeters,
      routeSeconds: _durationSeconds,
      speed: _speed,
      locationAccuracy: toHospital ? null : widget.incident.locationAccuracy,
      atLabel: toHospital ? 'At the hospital' : 'At the incident location',
    );
  }

  @override
  Widget build(BuildContext context) {
    final me = _me;
    final dest = _dest;
    final incidentPoint = LatLng(widget.incident.latitude, widget.incident.longitude);
    final transporting = widget.status.value == 'transported';
    final hospitalKnown = transporting && widget.hospital.value != null;
    final line = me == null ? const <LatLng>[] : (_route.isNotEmpty ? _route : <LatLng>[me, dest]);
    final reading = _distanceDisplay(me, hospitalKnown);

    return Scaffold(
      appBar: AppBar(title: const Text('Navigation')),
      body: Stack(children: [
        FlutterMap(
          mapController: _mapCtrl,
          options: MapOptions(
            initialCenter: me ?? dest,
            initialZoom: 16,
            // Keep north up: no map rotation.
            interactionOptions: const InteractionOptions(
              flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
            ),
            onMapReady: () => _mapReady = true,
            onPositionChanged: (camera, hasGesture) {
              _zoom = camera.zoom;
              // A real pan by the user stops the camera following.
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
            if (_route.isNotEmpty &&
                (_route.last.latitude != dest.latitude ||
                    _route.last.longitude != dest.longitude))
              PolylineLayer(polylines: [
                Polyline(
                  points: [_route.last, dest],
                  color: kRed,
                  strokeWidth: 3,
                  pattern: StrokePattern.dashed(segments: const [6, 4]),
                ),
              ]),
            MarkerLayer(markers: [
              // While transporting, the incident stays visible and the hospital
              // becomes the destination marker.
              if (hospitalKnown)
                Marker(
                  point: incidentPoint,
                  width: 44,
                  height: 44,
                  alignment: Alignment.topCenter,
                  child: Icon(Icons.location_pin, size: 44, color: Colors.purple.shade700),
                )
              else
                Marker(
                  point: dest,
                  width: 44,
                  height: 44,
                  alignment: Alignment.topCenter,
                  child: Icon(Icons.location_pin, size: 44, color: kRed),
                ),
              if (hospitalKnown)
                Marker(
                  point: dest,
                  width: 38,
                  height: 38,
                  alignment: Alignment.topCenter,
                  child: Icon(Icons.local_hospital, size: 34, color: Colors.green.shade700),
                ),
              if (me != null)
                Marker(point: me, width: 36, height: 36, child: _meMarker()),
            ]),
            ExpandableAttributionLayer(
              expandedBuilder: (context) => const Text(
                '© OpenStreetMap contributors',
                style: TextStyle(fontSize: 11, color: Colors.black87),
              ),
            ),
          ],
        ),
        Positioned(top: 12, left: 12, right: 12, child: _infoCard(transporting, reading)),
        Positioned(
          right: 16,
          bottom: 24,
          child: FloatingActionButton.extended(
            onPressed: _recenter,
            backgroundColor: _follow ? kNavy : kRed,
            foregroundColor: Colors.white,
            icon: const Icon(Icons.my_location),
            label: const Text('Recenter'),
          ),
        ),
      ]),
    );
  }

  Widget _infoCard(bool transporting, DistanceDisplay? reading) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8)],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(transporting ? Icons.local_hospital_outlined : Icons.location_on_outlined,
                color: kRed),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'To: $_destinationLabel',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700, color: kNavy),
              ),
            ),
          ]),
          const SizedBox(height: 6),
          if (reading != null) ...[
            Text(
              reading.etaLabel == null
                  ? reading.distanceLabel
                  : '${reading.distanceLabel} · about ${reading.etaLabel}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: kNavy),
            ),
            if (_accuracy != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  'GPS accuracy: ${_accuracy!.round()} m',
                  style: const TextStyle(fontSize: 11, color: kMute),
                ),
              ),
            if (_routeError != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(_routeError!, style: const TextStyle(fontSize: 11, color: kRed)),
              ),
          ] else if (_loading)
            const Text('Getting the driving route...',
                style: TextStyle(fontSize: 12, color: kMute))
          else if (_routeError != null)
            Text(_routeError!, style: const TextStyle(fontSize: 12, color: kRed))
          else
            const Text('Waiting for your GPS position...',
                style: TextStyle(fontSize: 12, color: kMute)),
          if (_gpsError != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_gpsError!, style: const TextStyle(fontSize: 12, color: kRed)),
            ),
        ]),
      );
}

double? _asDouble(Object? value) =>
    value == null ? null : double.tryParse(value.toString());
