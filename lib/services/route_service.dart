import 'package:dio/dio.dart';
import 'package:latlong2/latlong.dart';

import 'distance_display.dart';

/// A driving route returned by the OSRM routing service.
class DrivingRoute {
  final List<LatLng> points;
  final double distanceMeters;
  final double durationSeconds;
  const DrivingRoute({
    required this.points,
    required this.distanceMeters,
    required this.durationSeconds,
  });
}

/// Fetches driving routes from the public OSRM server.
///
/// This is a public demo server without an API key; it can be slow or rate
/// limited, so callers must handle failures and fall back to a straight line.
class RouteService {
  RouteService._();

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 8),
  ));

  /// Snaps a point to the nearest drivable road using OSRM's nearest service.
  static Future<LatLng> _snap(LatLng p) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://router.project-osrm.org/nearest/v1/driving/'
        '${p.longitude.toStringAsFixed(6)},${p.latitude.toStringAsFixed(6)}',
      );
      final data = res.data;
      final waypoints = data?['waypoints'];
      if (waypoints is List && waypoints.isNotEmpty) {
        final loc = (waypoints.first as Map?)?['location'];
        if (loc is List && loc.length >= 2) {
          return LatLng(
            (loc[1] as num).toDouble(),
            (loc[0] as num).toDouble(),
          );
        }
      }
    } catch (_) {
      // Fall back to the original point if snapping is unavailable.
    }
    return p;
  }

  static Future<DrivingRoute> driving(LatLng from, LatLng to) async {
    // Under 300 m the two points are effectively in the same street; snapping
    // them to the road network can add a long detour to the driven distance,
    // so the exact coordinates are used as they are.
    final straight = const Distance().as(LengthUnit.Meter, from, to);
    final snapToRoads = straight >= kRoadDistanceThreshold;
    final snappedFrom = snapToRoads ? await _snap(from) : from;
    final snappedTo = snapToRoads ? await _snap(to) : to;

    final coords =
        '${snappedFrom.longitude.toStringAsFixed(6)},${snappedFrom.latitude.toStringAsFixed(6)}'
        ';${snappedTo.longitude.toStringAsFixed(6)},${snappedTo.latitude.toStringAsFixed(6)}';
    final url = 'https://router.project-osrm.org/route/v1/driving/$coords'
        '?alternatives=true&overview=full&geometries=geojson&steps=false';

    final res = await _dio.get<Map<String, dynamic>>(url);
    final data = res.data;
    if (data == null) throw 'Empty route response.';

    final routes = (data['routes'] as List?) ?? const [];
    if (routes.isEmpty) throw 'No route found.';

    // Pick the fastest alternative; distance breaks ties.
    Map<String, dynamic> best = Map<String, dynamic>.from(routes.first as Map);
    for (final r in routes.skip(1)) {
      final m = Map<String, dynamic>.from(r as Map);
      final dur = (m['duration'] as num?)?.toDouble() ?? double.infinity;
      final dist = (m['distance'] as num?)?.toDouble() ?? double.infinity;
      final bestDur = (best['duration'] as num?)?.toDouble() ?? double.infinity;
      final bestDist = (best['distance'] as num?)?.toDouble() ?? double.infinity;
      if (dur < bestDur || (dur == bestDur && dist < bestDist)) {
        best = m;
      }
    }

    final geometry = best['geometry'] as Map?;
    final rawPoints = (geometry?['coordinates'] as List?) ?? const [];
    final points = <LatLng>[
      for (final c in rawPoints)
        LatLng(
          ((c as List)[1] as num).toDouble(),
          (c[0] as num).toDouble(),
        ),
    ];
    if (points.isEmpty) throw 'No route found.';

    return DrivingRoute(
      points: points,
      distanceMeters: (best['distance'] as num?)?.toDouble() ?? 0,
      durationSeconds: (best['duration'] as num?)?.toDouble() ?? 0,
    );
  }
}