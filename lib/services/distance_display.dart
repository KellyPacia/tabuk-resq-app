import 'dart:math' as math;

/// Straight-line distance (metres) below which the app shows the direct
/// distance instead of the OSRM road distance.
///
/// OSRM snaps both ends to the nearest drivable road; for two points a few
/// dozen metres apart that snap can add hundreds of metres of detour, so the
/// direct distance is what the responder and the citizen should see there.
const double kRoadDistanceThreshold = 300;

/// The distance and ETA to show for a responder heading to a destination.
///
/// [meters] and [seconds] always describe the same journey: when the shown
/// distance is the straight line, the ETA is scaled from the driven route (or
/// from the reported speed) to match it.
class DistanceDisplay {
  /// The distance that is shown, in metres.
  final double meters;

  /// The ETA that belongs to [meters], in seconds. Zero when already there.
  final double? seconds;

  /// True when [meters] is the straight-line distance.
  final bool straightLine;

  /// True when the responder counts as being at the destination.
  final bool atLocation;

  /// The wording used instead of a number when [atLocation] is true.
  final String atLabel;

  const DistanceDisplay({
    required this.meters,
    required this.seconds,
    required this.straightLine,
    required this.atLocation,
    required this.atLabel,
  });

  /// Picks the distance to show from the straight-line and OSRM values.
  ///
  /// - under [kRoadDistanceThreshold] the straight-line distance wins, so road
  ///   snapping never inflates it;
  /// - at or above it the OSRM route distance is used when available;
  /// - within `max(30 m, the incident's location_accuracy)` the destination is
  ///   reported as "At the ..." instead of a number.
  static DistanceDisplay? resolve({
    required double? straightMeters,
    double? routeMeters,
    double? routeSeconds,
    double? speed,
    double? locationAccuracy,
    String atLabel = 'At the incident location',
  }) {
    if (straightMeters == null) {
      if (routeMeters == null) return null;
      return DistanceDisplay(
        meters: routeMeters,
        seconds: routeSeconds ?? _secondsAt(routeMeters, speed),
        straightLine: false,
        atLocation: false,
        atLabel: atLabel,
      );
    }

    final near = straightMeters < kRoadDistanceThreshold;
    final meters = near ? straightMeters : (routeMeters ?? straightMeters);

    // The citizen's report carries its own GPS accuracy; being inside that
    // radius (never less than 30 m) means the responder has arrived.
    final accuracy = locationAccuracy ?? 0;
    final atThreshold =
        math.min(kRoadDistanceThreshold, math.max(30.0, accuracy));
    final atLocation = near && straightMeters < atThreshold;

    double? seconds;
    if (atLocation) {
      seconds = 0;
    } else if (near) {
      if (routeSeconds != null && routeMeters != null && routeMeters > 1) {
        // Keep the driven ETA but for the shorter distance actually shown.
        seconds = routeSeconds * (meters / routeMeters);
      } else {
        seconds = _secondsAt(meters, speed);
      }
    } else {
      seconds = routeSeconds ?? _secondsAt(meters, speed);
    }

    return DistanceDisplay(
      meters: meters,
      seconds: seconds,
      straightLine: near,
      atLocation: atLocation,
      atLabel: atLabel,
    );
  }

  String get distanceLabel => atLocation ? atLabel : formatMeters(meters);

  String? get etaLabel => seconds == null ? null : formatEta(seconds!);

  static double? _secondsAt(double meters, double? speed) {
    final v = (speed != null && speed > 0.5) ? speed : 8.3; // 30 km/h fallback
    return meters / v;
  }
}

/// "42 m" under a kilometre, "1.2 km" above it.
String formatMeters(double meters) => meters >= 1000
    ? '${(meters / 1000).toStringAsFixed(1)} km'
    : '${meters.round()} m';

/// "Arrived" at zero, otherwise the ETA rounded up to whole minutes.
String formatEta(double seconds) {
  if (seconds <= 0) return 'Arrived';
  final minutes = (seconds / 60).ceil();
  return minutes <= 1 ? '1 min' : '$minutes min';
}
