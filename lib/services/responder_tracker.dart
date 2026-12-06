import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import 'api.dart';

/// Sends the responder's GPS position every 5 seconds while a mission is live.
///
/// On Android the position stream runs inside Geolocator's foreground service
/// with an ongoing notification, so pings keep arriving while the app is in the
/// background or the screen is off. A failed ping is skipped; the next position
/// tries again.
class ResponderLocationTracker extends ChangeNotifier {
  ResponderLocationTracker._();
  static final ResponderLocationTracker instance = ResponderLocationTracker._();

  static const interval = Duration(seconds: 5);

  StreamSubscription<Position>? _stream;
  int? _incidentId;
  Position? _lastPosition;
  DateTime? _lastSentAt;
  DateTime? _lastAttemptAt;
  String? _lastError;
  bool _sending = false;

  bool get active => _stream != null;
  int? get incidentId => _incidentId;

  /// The most recent GPS fix, so the map can start where the responder is.
  Position? get lastPosition => _lastPosition;

  DateTime? get lastSentAt => _lastSentAt;
  String? get lastError => _lastError;

  /// Starts sharing [incidentId]. Location permission must already be granted;
  /// the explanation screen asks for "While using the app" and "All the time".
  Future<void> start(int incidentId) async {
    if (active && _incidentId == incidentId) return;

    await stop(notify: false);

    final permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw 'Location permission is needed to share your live position with the citizen tracking this incident.';
    }
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw 'Please turn on location (GPS) to share your live position.';
    }

    _incidentId = incidentId;
    _lastError = null;
    _lastSentAt = null;
    _lastAttemptAt = null;

    _stream = Geolocator.getPositionStream(locationSettings: _settings()).listen(
      (position) {
        _lastPosition = position;
        notifyListeners();
        unawaited(_send(position));
      },
      onError: (Object error) {
        _lastError = error.toString();
        notifyListeners();
      },
    );

    notifyListeners();
    unawaited(_send(null));
  }

  LocationSettings _settings() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        intervalDuration: interval,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Sharing location for incident',
          notificationText:
              'Your live position is shared with CDRMMO while this incident is active.',
          notificationChannelName: 'Incident location',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    }
    return const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 0,
    );
  }

  Future<void> stop({bool notify = true}) async {
    await _stream?.cancel();
    _stream = null;
    _incidentId = null;
    _lastSentAt = null;
    _lastAttemptAt = null;
    _lastError = null;
    if (notify) notifyListeners();
  }

  Future<void> _send(Position? known) async {
    final id = _incidentId;
    if (id == null || _sending) return;

    final now = DateTime.now();
    final last = _lastAttemptAt;
    if (last != null &&
        now.difference(last) < interval - const Duration(milliseconds: 500)) {
      return;
    }
    _lastAttemptAt = now;
    _sending = true;
    try {
      final position = known ??
          await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: Duration(seconds: 8),
            ),
          );
      if (_incidentId != id) return;
      _lastPosition = position;
      await Api.instance.sendLocation(
        incidentId: id,
        latitude: position.latitude,
        longitude: position.longitude,
        speed: position.speed >= 0 ? position.speed : null,
        heading: position.heading >= 0 ? position.heading % 360 : null,
      );
      _lastSentAt = DateTime.now();
      _lastError = null;
    } catch (e) {
      _lastError = e.toString();
    } finally {
      _sending = false;
      notifyListeners();
    }
  }
}
