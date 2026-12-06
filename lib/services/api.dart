import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../app_navigator.dart';
import '../config.dart';
import '../models.dart';

/// Bytes downloaded from an authenticated incident media endpoint.
class MediaPayload {
  final Uint8List bytes;
  final String? mimeType;
  const MediaPayload(this.bytes, this.mimeType);
}

/// All server calls live here. With useMock = true it returns fake data.
class Api {
  Api._() {
    _dio.interceptors.add(_RetryInterceptor(_dio));
    _dio.interceptors.add(_SessionExpiredInterceptor(this));
  }
  static final Api instance = Api._();

  final Dio _dio = Dio(BaseOptions(
    baseUrl: apiBaseUrl,
    connectTimeout: const Duration(seconds: 30),
    receiveTimeout: const Duration(seconds: 30),
    headers: {'Accept': 'application/json', 'ngrok-skip-browser-warning': 'true'},
  ));
  final _storage = const FlutterSecureStorage();
  String? token;

  /// Called by the session-expired interceptor so AuthState can clear its user.
  void Function()? onSessionExpired;
  bool _sessionExpiredHandling = false;

  final Map<int, Incident> _mock = {};
  int _mockId = 0;
  bool _mockExtraAlert = false;

  Options get _auth => Options(headers: {'Authorization': 'Bearer $token'});

  /// The server sends the OTP email while the request is still open, so these
  /// two POSTs can take far longer than the 30 s default read timeout.
  Options get _otpOptions => Options(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 90),
      );

  // ---------- password reset ----------
  Future<void> requestPasswordReset(String email) async {
    if (useMock) {
      await _wait();
      return;
    }
    await _call(() => _dio.post('/password/forgot',
        data: {'email': email}, options: _otpOptions));
  }

  Future<void> resetPassword({
    required String email,
    required String otp,
    required String password,
  }) async {
    if (useMock) {
      await _wait();
      return;
    }
    await _call(() => _dio.post('/password/reset', data: {
          'email': email,
          'otp': otp,
          'password': password,
          'password_confirmation': password,
        }));
  }

  /// Headers for Image.network and other non-Dio downloads of private media.
  Map<String, String> get mediaHeaders => {
        if (token != null) 'Authorization': 'Bearer $token',
        'ngrok-skip-browser-warning': 'true',
      };

  Future<void> _wait() => Future.delayed(const Duration(milliseconds: 600));

  // ---------- helpers ----------
  Future<T> _call<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on DioException catch (e) {
      throw _mapError(e);
    }
  }

  // Reaching this means the retry interceptor already gave up, so the
  // "Cannot reach the server" message is only shown after every retry failed.
  ApiException _mapError(DioException e) {
    final hint = _hint(e);
    final res = e.response;
    if (res == null) {
      final slow = e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout;
      return ApiException(slow
          ? 'Cannot reach the server. The connection timed out after several tries. $hint'
          : 'Cannot reach the server. Check your internet connection and try again. $hint');
    }
    final code = res.statusCode ?? 0;
    final data = res.data;
    Map<String, dynamic>? errors;
    String msg = '';
    if (data is Map) {
      if (data['errors'] is Map) {
        errors = Map<String, dynamic>.from(data['errors'] as Map);
      }
      if (data['message'] is String) {
        msg = data['message'] as String;
      }
      if (errors != null && errors.isNotEmpty) {
        final parts = <String>[];
        errors.forEach((k, v) {
          final first = v is List && v.isNotEmpty ? v.first : v;
          parts.add('$k: $first');
        });
        if (parts.isNotEmpty) {
          msg = msg.isEmpty ? parts.join('\n') : '$msg\n${parts.join('\n')}';
        }
      }
    }
    if (code == 503) {
      msg = 'Email could not be sent, try again';
    } else     if (code == 429) {
      msg = 'Too many tries, please wait';
    }
    if (msg.isEmpty) {
      if (code == 401) {
        msg = 'Wrong email or password.';
      } else if (code == 403) {
        msg = 'This account is not allowed to do that.';
      } else if (code == 422) {
        msg = 'Some details are invalid. Please check your entries.';
      } else if (code >= 500) {
        msg = 'The server had a problem. Try again in a moment.';
      } else {
        msg = 'Request failed ($code).';
      }
    }
    return ApiException('$msg $hint', code, errors);
  }

  /// A short technical suffix, e.g. "(receiveTimeout)" or "(status 404)", so
  /// the real cause can be read on the phone without a debugger attached.
  String _hint(DioException e) {
    final code = e.response?.statusCode;
    if (code != null) return '(status $code)';
    final inner = e.error?.toString();
    if (inner == null || inner.isEmpty) return '(${e.type.name})';
    final short = inner.length > 90 ? '${inner.substring(0, 90)}...' : inner;
    return '(${e.type.name}: $short)';
  }

  /// Accepts {..}, {data:{..}} or {incident:{..}}.
  Map<String, dynamic> _asMap(dynamic data) {
    dynamic d = data;
    if (d is Map && d['data'] is Map) d = d['data'];
    if (d is Map && d['incident'] is Map) d = d['incident'];
    return Map<String, dynamic>.from(d as Map);
  }

  /// Accepts [..], {data:[..]}, {alerts:[..]} or {incidents:[..]}.
  List<dynamic> _asList(dynamic data) {
    if (data is List) return data;
    if (data is Map) {
      for (final k in ['data', 'alerts', 'incidents', 'advisories', 'photos']) {
        if (data[k] is List) return data[k] as List;
      }
    }
    return const [];
  }

  // ---------- account ----------
  Future<AppUser> login(String id, String password) async {
    if (useMock) {
      await _wait();
      token = 'mock';
      final responder = id.toLowerCase().contains('responder');
      final account = AppUser(
        id: 1,
        name: responder ? 'Responder (demo)' : 'Resident (demo)',
        role: responder ? 'responder' : 'citizen',
        responderStatus: responder ? 'approved' : 'none',
      );
      await saveSession(account);
      return account;
    }
    final res = await _call(
            () => _dio.post('/login', data: {'login': id.trim(), 'password': password}));
    return _saveLogin(res.data);
  }

  Future<AppUser> register({
    required String name,
    required String email,
    required String phone,
    required String password,
    String role = 'citizen',
    String? responderIdNumber,
    String? responderAgency,
  }) async {
    final isResponder = role == 'responder';
    if (useMock) {
      await _wait();
      if (isResponder) {
        // Demo: a responder signup is a citizen account awaiting approval.
        await clearSession();
        return AppUser(
          id: 1,
          name: name,
          role: 'citizen',
          responderStatus: 'pending',
        );
      }
      token = 'mock';
      final account = AppUser(id: 1, name: name, role: 'citizen');
      await saveSession(account);
      return account;
    }
    final res = await _call(() => _dio.post('/register', data: {
          'name': name,
          'email': email,
          'phone': phone,
          'password': password,
          'password_confirmation': password,
          'role': role,
          'responder_id_number': ?responderIdNumber,
          'responder_agency': ?responderAgency,
        }));
    final data = Map<String, dynamic>.from(res.data as Map);
    final account = AppUser.fromJson(Map<String, dynamic>.from(data['user'] as Map));
    // A responder application has no session yet; only citizens are signed in.
    final newToken = data['token'];
    if (!isResponder && newToken != null && newToken.toString().isNotEmpty) {
      token = newToken.toString();
      await saveSession(account);
    }
    return account;
  }

  // ---------- registration OTP ----------
  Future<String> requestRegisterOtp({
    required String name,
    required String email,
    required String phone,
    required String password,
    required String passwordConfirmation,
    required String role,
    String? responderIdNumber,
    String? responderAgency,
  }) async {
    if (useMock) {
      await _wait();
      return 'OTP sent';
    }
    final res = await _call(() => _dio.post('/register/request-otp', data: {
          'name': name,
          'email': email,
          'phone': phone,
          'password': password,
          'password_confirmation': passwordConfirmation,
          'role': role,
          if (role == 'responder') 'responder_id_number': responderIdNumber,
          if (role == 'responder') 'responder_agency': responderAgency,
        }, options: _otpOptions));
    if (res.data is Map && res.data['message'] is String) {
      return res.data['message'] as String;
    }
    return 'OTP sent';
  }

  Future<void> resendRegisterOtp(String email) async {
    if (useMock) {
      await _wait();
      return;
    }
    await _call(() => _dio.post('/register/resend-otp',
        data: {'email': email}, options: _otpOptions));
  }

  Future<AppUser> verifyRegisterOtp({
    required String email,
    required String otp,
  }) async {
    if (useMock) {
      await _wait();
      token = 'mock';
      final account = AppUser(id: 1, name: 'Resident (demo)', role: 'citizen');
      await saveSession(account);
      return account;
    }
    final res = await _call(
        () => _dio.post('/register/verify-otp', data: {'email': email, 'otp': otp}));
    final data = Map<String, dynamic>.from(res.data as Map);
    token = data['token'].toString();
    final account = AppUser.fromJson(Map<String, dynamic>.from(data['user'] as Map));
    await saveSession(account);
    return account;
  }

  // ---------- saved session ----------
  static const _tokenKey = 'token';
  static const _roleKey = 'role';
  static const _nameKey = 'name';
  static const _idKey = 'user_id';
  static const _responderKey = 'responder_status';
  static const _dutyKey = 'duty_status';

  /// Saves the Sanctum token and the account (role included), so the next app
  /// start can go to the right home screen even before GET /me answers.
  Future<void> saveSession(AppUser user) async {
    try {
      await _storage.write(key: _tokenKey, value: token);
      await _storage.write(key: _roleKey, value: user.role);
      await _storage.write(key: _nameKey, value: user.name);
      await _storage.write(key: _idKey, value: '${user.id}');
      await _storage.write(key: _responderKey, value: user.responderStatus);
      await _storage.write(key: _dutyKey, value: user.dutyStatus ?? '');
    } catch (_) {
      // A storage failure must not break the sign-in that just succeeded.
    }
  }

  /// A storage read that can never keep the splash screen up forever.
  Future<String?> _readSaved(String key) =>
      _storage.read(key: key).timeout(const Duration(seconds: 4));

  /// Puts the saved token back on Dio and returns the saved account, or null
  /// when nothing was saved (first run, or after Logout).
  Future<AppUser?> loadStoredSession() async {
    try {
      final saved = await _readSaved(_tokenKey);
      if (saved == null || saved.isEmpty) return null;
      token = saved;
      final dutySaved = await _readSaved(_dutyKey);
      return AppUser(
        id: int.tryParse(await _readSaved(_idKey) ?? '') ?? 0,
        name: (await _readSaved(_nameKey)) ?? 'Resident',
        role: (await _readSaved(_roleKey)) ?? 'citizen',
        responderStatus: (await _readSaved(_responderKey)) ?? 'none',
        dutyStatus: (dutySaved == null || dutySaved.isEmpty) ? null : dutySaved,
      );
    } catch (_) {
      return null;
    }
  }

  /// Drops the saved session. Only an explicit Logout or a 401 calls this;
  /// a network error must never log the user out.
  Future<void> clearSession() async {
    token = null;
    try {
      for (final k in [_tokenKey, _roleKey, _nameKey, _idKey, _responderKey, _dutyKey]) {
        await _storage.delete(key: k);
      }
    } catch (_) {
      // Nothing saved is the same outcome as an empty store.
    }
  }

  /// Called by the session-expired interceptor. Clears storage and notifies the
  /// app so the user is sent back to the login screen.
  Future<void> handleSessionExpired() async {
    if (_sessionExpiredHandling) return;
    _sessionExpiredHandling = true;
    final ctx = navigatorKey.currentContext;
    await clearSession();
    onSessionExpired?.call();
    if (ctx != null && ctx.mounted) {
      ScaffoldMessenger.of(ctx)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Session expired. Please log in again.')));
    }
    navigatorKey.currentState?.popUntil((r) => r.isFirst);
    _sessionExpiredHandling = false;
  }

  /// Validates the saved token with GET /me and returns the fresh account.
  Future<AppUser> me() async {
    if (useMock) {
      final saved = await loadStoredSession();
      if (saved == null) {
        throw const ApiException('Your session has ended. Please log in again.', 401);
      }
      return saved;
    }
    // Short timeouts and no retries: a dead connection must not hold the
    // splash screen for minutes. The caller keeps the saved session instead.
    final res = await _call(() => _dio.get('/me', options: Options(
          headers: {'Authorization': 'Bearer $token'},
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
          extra: {_RetryInterceptor.skipKey: true},
        )));
    final data = res.data;
    final map = data is Map && data['user'] is Map
        ? Map<String, dynamic>.from(data['user'] as Map)
        : _asMap(data);
    return AppUser.fromJson(map);
  }

  Future<AppUser> _saveLogin(dynamic data) async {
    token = data['token'].toString();
    final account = AppUser.fromJson(Map<String, dynamic>.from(data['user'] as Map));
    await saveSession(account);
    return account;
  }

  // ---------- device tokens ----------
  Future<void> registerDeviceToken(String token) async {
    if (useMock) return;
    await _call(() => _dio.post('/device-token',
          data: {'token': token, 'platform': 'android'}, options: _auth));
  }

  Future<void> unregisterDeviceToken(String token) async {
    if (useMock) return;
    await _call(() => _dio.delete('/device-token',
          data: {'token': token}, options: _auth));
  }

  // ---------- resident ----------
  Future<IncidentSubmission> createIncident({
    required double lat,
    required double lng,
    bool isSos = false,
    String? accidentType,
    String? severity,
    String? story,
    String? photoPath,
    String? voicePath,
    String? idempotencyKey,
    double? locationAccuracy,
    int? casualtiesCount,
  }) async {
    if (useMock) {
      await _wait();
      final i = Incident(
        id: ++_mockId,
        referenceNo: 'RQ-DEMO-${_mockId.toString().padLeft(4, '0')}',
        accidentType: accidentType ?? 'other',
        severity: severity,
        status: 'new',
        latitude: lat,
        longitude: lng,
        sceneLocation: null,
        callerPhone: null,
        isSos: isSos,
        createdAt: DateTime.now(),
      );
      _mock[i.id] = i;
      return IncidentSubmission(incident: i);
    }
    final hasStory = story != null && story.isNotEmpty;
    final form = FormData.fromMap({
      'latitude': lat,
      'longitude': lng,
      'location_accuracy': ?locationAccuracy,
      'is_sos': isSos ? 1 : 0,
      'casualties_count': ?casualtiesCount,
      'accident_type': ?accidentType,
      'severity': ?severity,
      if (hasStory) 'voice_transcript': story,
      if (hasStory) 'story': story,
      if (hasStory) 'description': story,
      if (photoPath != null) 'photo': await MultipartFile.fromFile(photoPath),
      if (voicePath != null) 'voice': await MultipartFile.fromFile(voicePath),
    });
    final headers = <String, String>{'Authorization': 'Bearer $token'};
    if (idempotencyKey != null) headers['Idempotency-Key'] = idempotencyKey;
    final res = await _call(() => _dio.post('/incidents', data: form, options: Options(headers: headers)));
    // Keep the whole body: duplicate = true means an active report already
    // covers this citizen or their area, and the server returns that existing
    // incident (with a message and the responder status) instead of creating
    // a new one. _asMap would unwrap it and lose those flags.
    final raw = res.data;
    final envelope = raw is Map
        ? Map<String, dynamic>.from(raw)
        : <String, dynamic>{};
    final body = envelope['data'] is Map
        ? Map<String, dynamic>.from(envelope['data'] as Map)
        : envelope;
    return IncidentSubmission.fromJson(body);
  }

  Future<Incident> getIncident(int id) async {
    if (useMock) {
      final i = _mock[id];
      if (i == null) throw const ApiException('Report not found.');
      // Demo: the status moves forward every 8 seconds.
      final step = (DateTime.now().difference(i.createdAt).inSeconds ~/ 8)
          .clamp(0, statusSteps.length - 1)
          .toInt();
      return i.copyWith(status: statusSteps[step]);
    }
    final res = await _call(() => _dio.get('/incidents/$id', options: _auth));
    return Incident.fromJson(_asMap(res.data));
  }

  // ---------- incident scene photos ----------
  Future<List<IncidentPhoto>> getIncidentPhotos(int id) async {
    if (useMock) {
      await _wait();
      return const [];
    }
    final res = await _call(() => _dio.get('/incidents/$id/photos', options: _auth));
    final list = _asList(res.data);
    final out = <IncidentPhoto>[];
    for (final e in list) {
      try {
        if (e is! Map) continue;
        out.add(IncidentPhoto.fromJson(Map<String, dynamic>.from(e)));
      } catch (_) {
        // Skip a single malformed item.
      }
    }
    return out;
  }

  Future<IncidentPhoto> uploadIncidentPhoto(
    int id, {
    required String filePath,
    String? caption,
    DateTime? takenAt,
    double? latitude,
    double? longitude,
    String? idempotencyKey,
  }) async {
    if (useMock) {
      await _wait();
      return IncidentPhoto(
        id: DateTime.now().millisecondsSinceEpoch,
        url: '',
        caption: caption,
        takenAt: takenAt,
      );
    }
    final form = FormData.fromMap({
      'photo': await MultipartFile.fromFile(filePath),
      if (caption != null && caption.trim().isNotEmpty) 'caption': caption.trim(),
      if (takenAt != null) 'taken_at': takenAt.toIso8601String(),
      'latitude': ?latitude,
      'longitude': ?longitude,
    });
    final headers = <String, String>{'Authorization': 'Bearer $token'};
    if (idempotencyKey != null) headers['Idempotency-Key'] = idempotencyKey;
    final res = await _call(() => _dio.post(
          '/incidents/$id/photos',
          data: form,
          options: Options(headers: headers),
        ));
    final data = res.data;
    Map<String, dynamic> map;
    if (data is Map && data['photo'] is Map) {
      map = Map<String, dynamic>.from(data['photo'] as Map);
    } else if (data is Map && data['data'] is Map && (data['data'] as Map)['photo'] is Map) {
      map = Map<String, dynamic>.from((data['data'] as Map)['photo'] as Map);
    } else if (data is Map && data['data'] is Map) {
      map = Map<String, dynamic>.from(data['data'] as Map);
    } else if (data is Map) {
      map = Map<String, dynamic>.from(data);
    } else {
      map = <String, dynamic>{};
    }
    return IncidentPhoto.fromJson(map);
  }

  Future<void> deleteIncidentPhoto(int incidentId, int photoId) async {
    if (useMock) {
      await _wait();
      return;
    }
    await _call(() => _dio.delete('/incidents/$incidentId/photos/$photoId', options: _auth));
  }

  // ---------- advisories ----------
  Future<List<Advisory>> getAdvisories() async {
    if (useMock) {
      await _wait();
      return [
        Advisory(
          id: 1,
          title: 'Heavy rain advisory',
          message: 'Expect heavy rainfall in low-lying barangays. Avoid flood-prone roads.',
          severity: 'warning',
          barangay: 'Tabuk City',
          publishedAt: DateTime.now().subtract(const Duration(hours: 1)),
        ),
        Advisory(
          id: 2,
          title: 'Road closure notice',
          message: 'Main road closed for repairs until further notice.',
          severity: 'info',
          barangay: 'Bulanao',
          publishedAt: DateTime.now().subtract(const Duration(hours: 3)),
        ),
      ];
    }
    final res = await _call(() => _dio.get('/advisories', options: _auth));
    final list = _asList(res.data);
    final out = <Advisory>[];
    for (final e in list) {
      try {
        if (e is! Map) continue;
        out.add(Advisory.fromJson(Map<String, dynamic>.from(e)));
      } catch (_) {
        // Skip a single malformed item; never empty the whole list.
      }
    }
    out.sort((a, b) {
      final pa = a.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final pb = b.publishedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final c = pb.compareTo(pa);
      if (c != 0) return c;
      return b.id.compareTo(a.id);
    });
    return out;
  }

  Future<Advisory> getAdvisory(int id) async {
    if (useMock) {
      await _wait();
      return Advisory(
        id: id,
        title: 'Advisory #$id',
        message: 'Full advisory message for item $id.',
        severity: 'info',
        barangay: 'Tabuk City',
        publishedAt: DateTime.now(),
      );
    }
    final res = await _call(() => _dio.get('/advisories/$id', options: _auth));
    final data = res.data;
    final map = data is Map && data['advisory'] is Map
        ? Map<String, dynamic>.from(data['advisory'] as Map)
        : _asMap(data);
    return Advisory.fromJson(map);
  }

  // ---------- account ----------
  Future<void> logout() async {
    if (useMock) {
      await _wait();
      return;
    }
    if (token == null) return;
    try {
      await _dio.post('/logout', options: _auth);
    } catch (_) {
      // Ignore: the session is dropped locally regardless.
    }
  }

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    if (useMock) {
      await _wait();
      return;
    }
    await _call(() => _dio.post('/change-password', data: {
          'current_password': currentPassword,
          'password': newPassword,
          'password_confirmation': newPassword,
        }, options: _auth));
  }

  // ---------- responder ----------

  /// GET /responder/alerts. The server answers {"alerts":[...],
  /// "duty_status":..., "on_duty":...}; the older bare list is still accepted.
  Future<ResponderAlerts> getAlerts() async {
    if (useMock) {
      await _wait();
      final now = DateTime.now();
      final list = [
        Incident(
          id: 101,
          referenceNo: 'RQ-DEMO-0101',
          accidentType: 'motorcycle_collision',
          severity: 'life_threatening',
          status: 'dispatched',
          latitude: 17.4724,
          longitude: 121.4676,
          sceneLocation: 'Dagupan Centro, Tabuk City',
          callerPhone: null,
          isSos: true,
          createdAt: now.subtract(const Duration(minutes: 2)),
        ),
        Incident(
          id: 102,
          referenceNo: 'RQ-DEMO-0102',
          accidentType: 'vehicle_collision',
          severity: 'serious',
          status: 'dispatched',
          latitude: 17.4985,
          longitude: 121.4375,
          sceneLocation: 'Tuga, Tabuk City',
          callerPhone: null,
          isSos: false,
          createdAt: now.subtract(const Duration(minutes: 6)),
        ),
      ];
      // Demo: a third alert arrives on the next poll so the alarm can be seen.
      if (_mockExtraAlert) {
        list.add(Incident(
          id: 103,
          referenceNo: 'RQ-DEMO-0103',
          accidentType: 'pedestrian_hit',
          severity: 'life_threatening',
          status: 'new',
          latitude: 17.4812,
          longitude: 121.4498,
          sceneLocation: 'Bulanao, Tabuk City',
          callerPhone: null,
          isSos: true,
          createdAt: now,
        ));
      }
      _mockExtraAlert = true;
      for (final i in list) {
        _mock[i.id] = i;
      }
      return ResponderAlerts(list, dutyStatus: dutyAvailable, onDuty: true);
    }
    final res = await _call(() => _dio.get('/responder/alerts', options: _auth));
    return ResponderAlerts.fromJson(res.data);
  }

  Future<void> setDuty(String status) async {
    if (useMock) return;
    // One canonical value for the server: never an enum.toString() or label.
    final v = normalizeDutyStatus(status) ?? status.trim().toLowerCase();
    debugPrint('setDuty: sending duty_status=$v');
    await _call(() => _dio.patch(
          '/responder/duty',
          data: {'duty_status': v},
          options: Options(headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          }),
        ));
  }

  /// Claims an incident for this responder. A 409 means somebody got it first.
  Future<void> acceptIncident(int id) async {
    if (useMock) return;
    await _call(() => _dio.post('/incidents/$id/accept', options: _auth));
  }

  static const _statusNames = {
    'enroute': 'en_route',
    'en-route': 'en_route',
    'en route': 'en_route',
    'onscene': 'on_scene',
    'on-scene': 'on_scene',
    'on scene': 'on_scene',
  };

  Future<void> updateStatus(int id, {required String status, int? hospitalId, String? note}) async {
    if (useMock) {
      final i = _mock[id];
      if (i != null) _mock[id] = i.copyWith(status: status);
      return;
    }
    final s = _statusNames[status.toLowerCase()] ?? status;
    await _call(() => _dio.post('/incidents/$id/status', data: {
          'status': s,
          'hospital_id': ?hospitalId,
          if (note != null && note.isNotEmpty) 'note': note,
        }, options: _auth));
  }

  /// PATCH /incidents/{id}/casualties — assigned responder only.
  Future<void> setCasualties(int id, int casualtiesCount) async {
    if (useMock) {
      final i = _mock[id];
      if (i != null) _mock[id] = i.copyWith(casualtiesCount: casualtiesCount);
      return;
    }
    await _call(() => _dio.patch(
          '/incidents/$id/casualties',
          data: {'casualties_count': casualtiesCount},
          options: _auth,
        ));
  }

  /// PATCH /incidents/{id}/hospital — assigned responder only.
  Future<void> setHospital(int id, int hospitalId) async {
    if (useMock) {
      final i = _mock[id];
      if (i != null) _mock[id] = i.copyWith(hospitalId: hospitalId);
      return;
    }
    await _call(() => _dio.patch(
          '/incidents/$id/hospital',
          data: {'hospital_id': hospitalId},
          options: _auth,
        ));
  }

  /// One live GPS ping while the responder is en route / on scene.
  Future<void> sendLocation({
    required int incidentId,
    required double latitude,
    required double longitude,
    double? speed,
    double? heading,
  }) async {
    if (useMock) return;
    await _call(() => _dio.post('/responder/location', data: {
          'incident_id': incidentId,
          'latitude': latitude,
          'longitude': longitude,
          'speed': ?speed,
          'heading': ?heading,
        }, options: _auth));
  }

  /// Downloads the private photo/voice file with the same bearer token used
  /// for the API. Used for audio, where the player needs the bytes.
  Future<MediaPayload> fetchMedia(String url) async {
    final res = await _call(() => _dio.get<List<int>>(
          url,
          options: Options(
            responseType: ResponseType.bytes,
            headers: {...mediaHeaders, 'Accept': '*/*'},
          ),
        ));
    final contentType =
        res.headers.value('content-type')?.split(';').first.trim();
    return MediaPayload(
      Uint8List.fromList(res.data ?? const <int>[]),
      (contentType == null || contentType.isEmpty) ? null : contentType,
    );
  }

  Future<void> submitPcr(int id, Map<String, Object?> payload, {String? idempotencyKey}) async {
    if (useMock) return _wait();
    final headers = <String, String>{'Authorization': 'Bearer $token'};
    if (idempotencyKey != null) headers['Idempotency-Key'] = idempotencyKey;
    await _call(() => _dio.post('/incidents/$id/pcr', data: payload, options: Options(headers: headers)));
  }

  /// Active hospitals nearest to the given pin, for the PCR receiving-hospital
  /// dropdown. Returns maps with at least id and name.
  Future<List<Map<String, dynamic>>> getNearestHospitals(
      double lat, double lng) async {
    if (useMock) {
      await _wait();
      return [
        {'id': 1, 'name': 'Kalinga Provincial Hospital', 'distance_km': 1.2},
        {'id': 2, 'name': 'Tabuk City Health Office', 'distance_km': 2.4},
      ];
    }
    final res = await _call(() => _dio.get(
          '/hospitals/nearest',
          queryParameters: {'lat': lat, 'lng': lng},
          options: _auth,
        ));
    final list = _asList(res.data);
    return list
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }
}

/// Retries a call up to 3 times (after 1 s, 2 s, 3 s) when the network fails.
/// An error status (4xx/5xx) is never retried: the server answered, so sending
/// the same request again would not help.
class _RetryInterceptor extends Interceptor {
  _RetryInterceptor(this._dio);

  final Dio _dio;

  static const _delays = [
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 3),
  ];
  static const _attemptKey = 'retry_attempt';

  /// Set on a request that must fail fast instead of being retried.
  static const skipKey = 'skip_retry';

  static bool _isRetryable(DioException e) {
    // Never retry a request that already received an HTTP response, even for
    // POSTs: the server answered, so resending would not help.
    if (e.response != null) return false;
    // A connection or send timeout means nothing was delivered, so any request
    // can be sent again. A connection error or receive timeout means the
    // request may already have reached the server, so only safe (idempotent)
    // requests are repeated: resending a POST there would send a second OTP
    // email or file a second incident report.
    final method = e.requestOptions.method.toUpperCase();
    final idempotent = method == 'GET' || method == 'HEAD';
    return switch (e.type) {
      DioExceptionType.connectionTimeout || DioExceptionType.sendTimeout => true,
      DioExceptionType.connectionError || DioExceptionType.receiveTimeout =>
        idempotent,
      _ => false,
    };
  }

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    final attempt = (err.requestOptions.extra[_attemptKey] as int?) ?? 0;
    if (err.requestOptions.extra[skipKey] == true ||
        !_isRetryable(err) ||
        attempt >= _delays.length) {
      handler.next(err);
      return;
    }
    await Future<void>.delayed(_delays[attempt]);
    final options = err.requestOptions;
    options.extra[_attemptKey] = attempt + 1;
    options.data = _replayable(options.data);
    try {
      handler.resolve(await _dio.fetch<dynamic>(options));
    } on DioException catch (e) {
      handler.next(e);
    }
  }

  /// A multipart body is a one-shot stream, so it needs a fresh copy to resend.
  Object? _replayable(Object? data) {
    if (data is FormData && data.isFinalized) return data.clone();
    if (data is MultipartFile && data.isFinalized) return data.clone();
    return data;
  }
}

class _SessionExpiredInterceptor extends Interceptor {
  _SessionExpiredInterceptor(this.api);
  final Api api;

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final status = err.response?.statusCode;
    final path = err.requestOptions.path;
    final isAuthEndpoint = path.endsWith('/login') ||
        path.endsWith('/logout') ||
        path.endsWith('/password/forgot') ||
        path.endsWith('/password/reset') ||
        path.endsWith('/register') ||
        path.endsWith('/register/request-otp') ||
        path.endsWith('/register/resend-otp') ||
        path.endsWith('/register/verify-otp');
    final deactivated = status == 403 && _isDeactivated(err);
    if (api.token != null &&
        !api._sessionExpiredHandling &&
        (status == 401 || deactivated) &&
        !isAuthEndpoint) {
      unawaited(api.handleSessionExpired());
    }
    handler.next(err);
  }

  bool _isDeactivated(DioException e) {
    final data = e.response?.data;
    String msg = '';
    if (data is Map) {
      if (data['message'] is String) msg = data['message'] as String;
      if (msg.isEmpty && data['errors'] is Map) {
        final errs = Map<String, dynamic>.from(data['errors'] as Map);
        if (errs.isNotEmpty) {
          final first = errs.values.first;
          msg = first is List && first.isNotEmpty ? first.first.toString() : first.toString();
        }
      }
    } else if (data is String) {
      msg = data;
    }
    return msg.toLowerCase().contains('deactivat');
  }
}
