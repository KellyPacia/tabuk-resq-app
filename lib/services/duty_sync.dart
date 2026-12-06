import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models.dart';
import 'api.dart';

/// The snackbar text for a duty change CDRRMO made on the server.
String dutyChangeMessage(String status) => switch (status) {
      dutyOffDuty => 'You are now OFF DUTY (set by CDRRMO)',
      dutyOnMission => 'You are now ON MISSION',
      _ => 'You are now ON DUTY (set by CDRRMO)',
    };

/// The responder's duty status, kept in step with the server.
///
/// One source of truth for the responder home screen: every alerts poll feeds
/// it the `duty_status`/`on_duty` returned with the queue, a duty_changed push
/// or an app resume refreshes it through GET /me, and the phone's own tap goes
/// through it too. A poll result never overrides a tap that is still in flight;
/// once that request finishes the server value wins again.
class DutySync extends ChangeNotifier {
  DutySync._();
  static final DutySync instance = DutySync._();

  String _status = dutyAvailable;
  bool _requestInFlight = false;
  bool _sawServer = false;
  bool _refreshing = false;
  int? _userId;
  String? _notice;

  String get status => _status;

  /// Polling, popups and sounds are on for every status but off_duty.
  bool get onDuty => _status != dutyOffDuty;

  /// True while this phone's own change request is in flight.
  bool get requestInFlight => _requestInFlight;

  String _keyFor(int? userId) =>
      userId == null ? 'duty_status_last' : 'duty_status_$userId';

  /// Seeds the control from the signed-in profile before the first poll, so
  /// the right segment is selected straight away. Never announces anything:
  /// nothing has changed yet.
  void seed(String? raw) {
    final v = normalizeDutyStatus(raw);
    if (v == null || _sawServer || v == _status) return;
    _status = v;
  }

  /// Reads the last status this device stored for [userId].
  Future<void> restore(int? userId) async {
    _userId = userId;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = normalizeDutyStatus(prefs.getString(_keyFor(userId)));
      if (saved != null && !_sawServer && saved != _status) {
        _status = saved;
        notifyListeners();
      }
    } catch (_) {
      // No stored value is the same as the default.
    }
  }

  /// Binds the signed-in account and takes the server's current value. Called
  /// after login and after the saved session is restored.
  Future<void> startFor(AppUser user) async {
    _userId = user.id;
    _sawServer = false;
    seed(user.dutyStatus);
    await refresh(announce: false);
  }

  /// Applies the duty status from a server response. Ignored while this
  /// phone's own request is in flight.
  ///
  /// [onDuty] covers responses that only send the flag; it cannot invent
  /// which on-duty status (available or on mission) to show, so an on-duty
  /// flag leaves a non-off-duty status alone.
  void applyServer(String? raw, {bool? onDuty, bool announce = true}) {
    if (_requestInFlight) return;
    var next = normalizeDutyStatus(raw);
    if (next == null && onDuty != null) {
      next = onDuty
          ? (_status == dutyOffDuty ? dutyAvailable : _status)
          : dutyOffDuty;
    }
    if (next == null) return;
    final first = !_sawServer;
    _sawServer = true;
    if (next == _status) return;
    _status = next;
    // A change noticed while the app was running is worth telling the
    // responder about; the very first reading of a session is not.
    if (announce && !first) _notice = dutyChangeMessage(next);
    unawaited(_persist());
    notifyListeners();
  }

  /// The pending "set by CDRRMO" snackbar text, consumed once.
  String? takeNotice() {
    final n = _notice;
    _notice = null;
    return n;
  }

  void beginRequest() {
    if (_requestInFlight) return;
    _requestInFlight = true;
    notifyListeners();
  }

  /// The server accepted this phone's change: adopt it and let polls win again.
  void completeRequest(String? raw) {
    final v = normalizeDutyStatus(raw);
    if (v != null) _status = v;
    _requestInFlight = false;
    _sawServer = true;
    unawaited(_persist());
    notifyListeners();
  }

  /// The request failed: keep the previous selection, let polls win again.
  void endRequest() {
    if (!_requestInFlight) return;
    _requestInFlight = false;
    notifyListeners();
  }

  /// Asks GET /me for the current duty status. Used by duty_changed pushes,
  /// app resume and after login; overlapping calls share one request.
  Future<void> refresh({bool announce = true}) async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final me = await Api.instance.me();
      _userId = me.id;
      applyServer(me.dutyStatus, announce: announce);
      await Api.instance.saveSession(me);
    } catch (_) {
      // Offline or signed out: keep the last known status.
    } finally {
      _refreshing = false;
    }
  }

  /// Forgets the previous account's status (called on logout).
  void reset() {
    _status = dutyAvailable;
    _requestInFlight = false;
    _sawServer = false;
    _notice = null;
    _userId = null;
    notifyListeners();
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyFor(_userId), _status);
    } catch (_) {
      // Storage is best effort; the server value is authoritative anyway.
    }
  }
}
