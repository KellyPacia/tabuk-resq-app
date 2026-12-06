import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_navigator.dart';
import 'models.dart';
import 'services/api.dart';
import 'services/duty_sync.dart';
import 'services/push_notifications.dart';
import 'services/responder_tracker.dart';

class AuthState extends ChangeNotifier {
  AuthState() {
    Api.instance.onSessionExpired = () {
      unawaited(_clearPendingPcrData());
      user = null;
      current = null;
      currentVerified = false;
      trackedIncidentId = null;
      notifyListeners();
    };
  }

  AppUser? user;
  Incident? current; // the report the resident is tracking (cached last known)
  bool currentVerified = false; // true only after the server confirmed it is active
  int? trackedIncidentId; // numeric id persisted across restarts

  /// True while the splash screen is up and the saved session is being checked.
  bool restoring = true;

  Future<void> signIn(String id, String password) async {
    final account = await Api.instance.login(id, password);
    // Refresh from the server profile so the responder's real duty status
    // (and any other server-side fields) is shown, not just the login payload.
    AppUser user = account;
    try {
      user = await Api.instance.me();
      await Api.instance.saveSession(user);
    } catch (_) {
      // Keep the login account if the profile call fails.
    }
    await _handleUserChange(user.id);
    this.user = user;
    notifyListeners();
    if (user.isApprovedResponder) {
      unawaited(DutySync.instance.startFor(user));
    }
    unawaited(PushNotifications.instance.onLoggedIn());
  }

  /// Keeps the signed-in profile's duty status equal to the server's value, so
  /// every screen reads the same status as the responder home control.
  Future<void> adoptDutyStatus(String status) async {
    final u = user;
    if (u == null || normalizeDutyStatus(u.dutyStatus) == status) return;
    user = u.copyWith(dutyStatus: status);
    notifyListeners();
    try {
      await Api.instance.saveSession(user!);
    } catch (_) {
      // The session copy is best effort; DutySync already holds the value.
    }
  }

  /// Requests an email OTP to start registration. Returns when the server
  /// accepts the request; the caller then opens the OTP screen.
  Future<String> requestRegisterOtp({
    required String name,
    required String email,
    required String phone,
    required String password,
    required String passwordConfirmation,
    required String role,
    String? responderIdNumber,
    String? responderAgency,
  }) =>
      Api.instance.requestRegisterOtp(
        name: name,
        email: email,
        phone: phone,
        password: password,
        passwordConfirmation: passwordConfirmation,
        role: role,
        responderIdNumber: responderIdNumber,
        responderAgency: responderAgency,
      );

  Future<void> resendRegisterOtp(String email) => Api.instance.resendRegisterOtp(email);

  /// Verifies the email OTP, saves the session like login, and signs in.
  Future<AppUser> verifyRegisterOtp({
    required String email,
    required String otp,
  }) async {
    final account = await Api.instance.verifyRegisterOtp(email: email, otp: otp);
    await _handleUserChange(account.id);
    user = account;
    notifyListeners();
    unawaited(PushNotifications.instance.onLoggedIn());
    return account;
  }

  /// Registers an account. A citizen is signed in right away; a responder
  /// application is left signed out until the CDRRMO admin approves it.
  Future<AppUser> registerAndSignIn({
    required String name,
    required String email,
    required String phone,
    required String password,
    String role = 'citizen',
    String? responderIdNumber,
    String? responderAgency,
  }) async {
    final account = await Api.instance.register(
      name: name,
      email: email,
      phone: phone,
      password: password,
      role: role,
      responderIdNumber: responderIdNumber,
      responderAgency: responderAgency,
    );
    if (role != 'responder') {
      await _handleUserChange(account.id);
      user = account;
      notifyListeners();
      unawaited(PushNotifications.instance.onLoggedIn());
    } else {
      notifyListeners();
    }
    return account;
  }

  /// Runs once at start: restores the token saved at login and asks GET /me
  /// who it belongs to. Only a 401 signs the user out; when the server cannot
  /// be reached the token is kept and the saved role is used instead.
  Future<void> restoreSession() async {
    try {
      final saved = await Api.instance.loadStoredSession();
      if (saved == null) {
        user = null;
      } else {
        try {
          user = await Api.instance.me();
          await Api.instance.saveSession(user!);
        } on ApiException catch (e) {
          if (e.statusCode == 401) {
            await Api.instance.clearSession();
            user = null;
          } else {
            user = saved; // offline or server trouble: stay signed in
          }
        } catch (_) {
          user = saved; // network failure: stay signed in
        }
      }
    } finally {
      restoring = false;
      if (user != null) {
        await _handleUserChange(user!.id);
        if (user!.isApprovedResponder) {
          unawaited(DutySync.instance.startFor(user!));
        }
        unawaited(PushNotifications.instance.onLoggedIn());
      }
      notifyListeners();
    }
  }

  void setCurrent(Incident? i, {bool verified = false}) {
    current = i;
    currentVerified = i != null && verified;
    trackedIncidentId = i?.id;
    notifyListeners();
    unawaited(_persistTracked(i));
  }

  /// Clears the tracked report and its cache (in memory and on disk).
  void clearTrackedIncident() {
    final uid = user?.id;
    current = null;
    currentVerified = false;
    trackedIncidentId = null;
    notifyListeners();
    unawaited(_clearTrackedPrefs(uid));
  }

  /// Alias kept for callers that think in terms of the cached incident.
  void clearCurrent() => clearTrackedIncident();

  Future<void> _persistTracked(Incident? i) async {
    final uid = user?.id;
    try {
      final prefs = await SharedPreferences.getInstance();
      final idKey = _idKeyFor(uid);
      final cacheKey = _cacheKeyFor(uid);
      if (i == null) {
        await prefs.remove(idKey);
        await prefs.remove(cacheKey);
      } else {
        await prefs.setInt(idKey, i.id);
        await prefs.setString(cacheKey, jsonEncode(i.toJson()));
      }
    } catch (_) {}
  }

  Future<void> _clearTrackedPrefs(int? uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_idKeyFor(uid));
      await prefs.remove(_cacheKeyFor(uid));
    } catch (_) {}
  }

  String _idKeyFor(int? uid) =>
      uid == null ? 'tracked_incident_id' : 'tracked_incident_id_$uid';
  String _cacheKeyFor(int? uid) =>
      uid == null ? 'tracked_incident_cache' : 'tracked_incident_cache_$uid';

  Future<void> _loadTrackedIncident(int userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cacheKey = _cacheKeyFor(userId);
      final idKey = _idKeyFor(userId);
      final raw = prefs.getString(cacheKey);
      if (raw != null) {
        final m = jsonDecode(raw);
        if (m is Map<String, dynamic>) {
          current = Incident.fromJson(m);
          trackedIncidentId = current?.id;
          currentVerified = false;
          notifyListeners();
          return;
        }
      }
      final id = prefs.getInt(idKey);
      if (id != null) trackedIncidentId = id;
    } catch (_) {}
  }

  void markPasswordChanged() {
    if (user != null) {
      user = user!.copyWith(mustChangePassword: false);
      notifyListeners();
    }
  }

  /// Logout is the only user action that removes the saved token.
  Future<void> signOut() async {
    await Api.instance.logout();
    await ResponderLocationTracker.instance.stop();
    await PushNotifications.instance.onLoggedOut();
    DutySync.instance.reset();
    await _clearPendingPcrData();
    await _clearTrackedPrefs(user?.id);
    user = null;
    current = null;
    currentVerified = false;
    trackedIncidentId = null;
    notifyListeners();
    await Api.instance.clearSession();
    navigatorKey.currentState?.popUntil((r) => r.isFirst);
  }

  /// Clears locally stored pending-PCR lists and drafts when the signed-in
  /// user changes, so a different account never sees another user's pending
  /// reports.
  Future<void> _handleUserChange(int newUserId) async {
    final prefs = await SharedPreferences.getInstance();
    final prev = prefs.getString('last_user_id');
    if (prev != null && prev != '$newUserId') {
      await _clearPendingPcrData();
      final prevId = int.tryParse(prev);
      if (prevId != null) await _clearTrackedPrefs(prevId);
      current = null;
      currentVerified = false;
      trackedIncidentId = null;
      notifyListeners();
    }
    await prefs.setString('last_user_id', '$newUserId');
    await _loadTrackedIncident(newUserId);
  }

  Future<void> _clearPendingPcrData() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs
        .getKeys()
        .where((k) =>
            k == 'pending_pcr' ||
            k.startsWith('pcr_draft_') ||
            k.startsWith('pcr_submitted_'))
        .toList();
    for (final k in keys) {
      await prefs.remove(k);
    }
  }
}
