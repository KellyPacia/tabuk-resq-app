import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:material_ui/material_ui.dart';

import '../app_navigator.dart';
import '../screens/advisories/advisories_screen.dart';
import '../screens/responder/incident_detail.dart';
import '../services/api.dart';
import 'duty_sync.dart';

/// Top-level handler for messages that arrive while the app is in the
/// background or terminated. Must be a top-level function.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
  } catch (_) {
    return;
  }
  final notification = message.notification;
  final type = message.data['type']?.toString();
  final isDuty = type == 'duty_changed';
  final isAdvisory = type == 'advisory' || message.data['advisory_id'] != null;
  if (notification != null) {
    // The system tray already shows the FCM notification; nothing to do.
    return;
  }
  // Data-only message: show it ourselves.
  final local = FlutterLocalNotificationsPlugin();
  final channelId = isDuty
      ? 'duty_status'
      : (isAdvisory ? 'advisories' : 'incident_alerts');
  final channelName = isDuty
      ? 'Duty status'
      : (isAdvisory ? 'Advisories' : 'Incident alerts');
  final channel = AndroidNotificationChannel(
    channelId,
    channelName,
    description: isDuty
        ? 'Changes CDRRMO makes to your duty status'
        : (isAdvisory
            ? 'Advisory notifications'
            : 'Road accident and incident updates'),
    importance: Importance.high,
    playSound: true,
  );
  await local
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.createNotificationChannel(channel);
  await local.show(
    message.hashCode,
    message.data['title']?.toString() ?? 'Alert',
    message.data['body']?.toString() ?? '',
    NotificationDetails(
      android: AndroidNotificationDetails(
        channelId,
        channelName,
        importance: Importance.high,
        priority: Priority.high,
        playSound: true,
      ),
    ),
    // A duty change must never carry an incident payload: tapping it may not
    // open an incident screen.
    payload: isDuty
        ? 'duty'
        : (isAdvisory
            ? 'advisory:${message.data['advisory_id']}'
            : message.data['incident_id']?.toString()),
  );
}

/// Manages Firebase Cloud Messaging: permissions, the Android notification
/// channel, foreground display, token registration and tap handling.
class PushNotifications {
  PushNotifications._();
  static final PushNotifications instance = PushNotifications._();

  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  String? _token;

  final StreamController<void> _advisoryArrivals =
      StreamController<void>.broadcast();
  Stream<void> get advisoryArrivals => _advisoryArrivals.stream;

  Future<void> init() async {
    if (_initialized) return;
    try {
      await Firebase.initializeApp();
    } catch (e) {
      debugPrint('Firebase init failed: $e');
      return;
    }
    try {
      const androidSettings =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const settings = InitializationSettings(android: androidSettings);
      await _local.initialize(
        settings,
        onDidReceiveNotificationResponse: _onLocalTap,
      );

      const incidentChannel = AndroidNotificationChannel(
        'incident_alerts',
        'Incident alerts',
        description: 'Road accident and incident updates',
        importance: Importance.high,
        playSound: true,
      );
      await _local
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(incidentChannel);

      const advisoryChannel = AndroidNotificationChannel(
        'advisories',
        'Advisories',
        description: 'Advisory notifications',
        importance: Importance.high,
        playSound: true,
      );
      await _local
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(advisoryChannel);

      const dutyChannel = AndroidNotificationChannel(
        'duty_status',
        'Duty status',
        description: 'Changes CDRRMO makes to your duty status',
        importance: Importance.high,
        playSound: true,
      );
      await _local
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(dutyChannel);

      await _local
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();

      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
      FirebaseMessaging.onMessage.listen(_onForeground);
      FirebaseMessaging.onMessageOpenedApp.listen(_onOpened);

      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) _onOpened(initial);

      FirebaseMessaging.instance.onTokenRefresh.listen((t) async {
        _token = t;
        await _sendTokenIfLoggedIn(t);
      });

      _initialized = true;
    } catch (e) {
      debugPrint('Push init failed: $e');
    }
  }

  /// Called after a successful login/registration. Ensures push is set up and
  /// registers the current FCM token with the backend.
  Future<void> onLoggedIn() async {
    await init();
    try {
      _token = await FirebaseMessaging.instance.getToken();
      if (_token != null) await _sendTokenIfLoggedIn(_token!);
    } catch (_) {}
  }

  Future<void> _sendTokenIfLoggedIn(String token) async {
    if (Api.instance.token == null) return;
    try {
      await Api.instance.registerDeviceToken(token);
    } catch (_) {}
  }

  /// Called on logout: tell the backend to forget this device's token.
  Future<void> onLoggedOut() async {
    String? t = _token;
    try {
      t ??= await FirebaseMessaging.instance.getToken();
    } catch (_) {}
    if (t != null) {
      try {
        await Api.instance.unregisterDeviceToken(t);
      } catch (_) {}
    }
    _token = null;
  }

  void _onForeground(RemoteMessage message) {
    if (message.data['type']?.toString() == 'duty_changed') {
      // Resync the control with the server; the home screen shows the snackbar.
      // Never an alert popup, a sound or an incident screen.
      unawaited(DutySync.instance.refresh());
      return;
    }
    final n = message.notification;
    if (n == null) return;
    final isHospital =
        message.data['type']?.toString() == 'hospital_assigned';
    final isAdvisory = message.data['type']?.toString() == 'advisory' ||
        message.data['advisory_id'] != null;
    if (isAdvisory) _advisoryArrivals.add(null);
    final channelId = isAdvisory ? 'advisories' : 'incident_alerts';
    final channelName = isAdvisory ? 'Advisories' : 'Incident alerts';
    _local.show(
      message.hashCode,
      n.title,
      n.body,
      NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          channelDescription: isAdvisory
              ? 'Advisory notifications'
              : 'Road accident and incident updates',
          importance: Importance.high,
          priority: Priority.high,
          playSound: true,
        ),
      ),
      // A hospital update belongs to the citizen's Track screen, never to the
      // responder incident screen, so it gets its own payload.
      payload: isAdvisory
          ? 'advisory:${message.data['advisory_id']}'
          : (isHospital
              ? 'track'
              : message.data['incident_id']?.toString()),
    );
  }

  void _onLocalTap(NotificationResponse response) {
    final payload = response.payload;
    if (payload == null) return;
    if (payload == 'duty') {
      unawaited(DutySync.instance.refresh());
      return;
    }
    if (payload == 'track') {
      // Hospital assignment: the Track screen shows it on its next refresh.
      return;
    }
    if (payload.startsWith('advisory:')) {
      _advisoryArrivals.add(null);
      _openAdvisory(payload.substring('advisory:'.length));
    } else {
      _openIncident(payload);
    }
  }

  void _onOpened(RemoteMessage message) {
    if (message.data['type']?.toString() == 'duty_changed') {
      // Cold start or background tap after a duty change: refresh the status and
      // open nothing. The message carries no incident id to follow.
      unawaited(DutySync.instance.refresh());
      return;
    }
    if (message.data['type']?.toString() == 'hospital_assigned') {
      // Nothing to open: the citizen's Track screen reads the hospital itself.
      return;
    }
    final advisoryId = message.data['advisory_id']?.toString();
    if (advisoryId != null) {
      _advisoryArrivals.add(null);
      _openAdvisory(advisoryId);
      return;
    }
    final id = message.data['incident_id']?.toString();
    if (id != null) _openIncident(id);
  }

  Future<void> _openIncident(String idStr) async {
    final id = int.tryParse(idStr);
    if (id == null) return;
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    try {
      final incident = await Api.instance.getIncident(id);
      nav.push(
        MaterialPageRoute(builder: (_) => IncidentDetail(incident: incident)),
      );
    } catch (_) {}
  }

  Future<void> _openAdvisory(String idStr) async {
    final id = int.tryParse(idStr);
    if (id == null) return;
    final nav = navigatorKey.currentState;
    if (nav == null) return;
    try {
      final advisory = await Api.instance.getAdvisory(id);
      nav.push(
        MaterialPageRoute(builder: (_) => AdvisoryDetailScreen(advisory: advisory)),
      );
    } catch (_) {}
  }
}