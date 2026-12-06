import 'dart:async';

import 'package:geolocator/geolocator.dart';

/// Thrown when the device location cannot be obtained for a user-facing reason
/// (service disabled, permission denied, or every acquisition attempt failed).
class LocationException implements Exception {
  final String message;
  final bool permissionOrService;
  const LocationException(this.message, {this.permissionOrService = false});

  @override
  String toString() => message;
}

/// Gets the phone's GPS position using a high-accuracy strategy:
/// - Stream positions at LocationAccuracy.best with distanceFilter 0.
/// - Ignore any fix whose timestamp is older than 10 seconds (stale/cached).
/// - Accept the first fix whose accuracy is 30 m or better.
/// - If none arrives within 15 s, use the best (smallest accuracy) fix
///   collected so far, as long as its accuracy is 150 m or better.
/// - Fallback after 25 s with the best fix obtained (sending its real accuracy).
/// - Never use getLastKnownPosition or a network/low-accuracy fix, and never
///   send made-up coordinates: if no fresh fix was obtained, fail.
///
/// [onProgress] is called with the latest accuracy in meters while waiting.
Future<Position> getPosition({
  Duration maxWait = const Duration(seconds: 25),
  void Function(double accuracy)? onProgress,
}) async {
  if (!await Geolocator.isLocationServiceEnabled()) {
    throw const LocationException(
      'Please turn on location (GPS).',
      permissionOrService: true,
    );
  }
  var p = await Geolocator.checkPermission();
  if (p == LocationPermission.denied) {
    p = await Geolocator.requestPermission();
  }
  if (p == LocationPermission.denied) {
    throw const LocationException(
      'Location permission is needed to send your position.',
      permissionOrService: true,
    );
  }
  if (p == LocationPermission.deniedForever) {
    throw const LocationException(
      'Location permission is permanently denied. Enable it in app settings.',
      permissionOrService: true,
    );
  }

  final completer = Completer<Position>();
  StreamSubscription<Position>? sub;
  Timer? t15;
  Timer? t25;
  Position? best;
  bool done = false;

  void finish(Position pos) {
    if (done) return;
    done = true;
    t15?.cancel();
    t25?.cancel();
    sub?.cancel();
    if (!completer.isCompleted) completer.complete(pos);
  }

  sub = Geolocator.getPositionStream(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.best,
      distanceFilter: 0,
    ),
  ).listen((pos) {
    if (done) return;
    // Ignore stale/cached fixes older than 10 seconds.
    if (DateTime.now().difference(pos.timestamp) > const Duration(seconds: 10)) {
      return;
    }
    onProgress?.call(pos.accuracy);
    if (best == null || pos.accuracy < best!.accuracy) best = pos;
    if (pos.accuracy <= 30) finish(pos);
  }, onError: (_) {});

  t15 = Timer(const Duration(seconds: 15), () {
    if (done) return;
    if (best != null && best!.accuracy <= 150) {
      finish(best!);
    }
  });

  t25 = Timer(maxWait, () {
    if (done) return;
    if (best != null) {
      finish(best!);
      return;
    }
    // No fresh fix obtained: fail rather than send made-up/cached coordinates.
    if (!completer.isCompleted) {
      completer.completeError(
        const LocationException('Could not get your location.'),
      );
    }
  });

  return completer.future;
}