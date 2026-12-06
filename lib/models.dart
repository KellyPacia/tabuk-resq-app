/// Canonical duty status strings accepted by the server (PATCH /responder/duty).
const dutyAvailable = 'available';
const dutyOnMission = 'on_mission';
const dutyOffDuty = 'off_duty';

/// Normalize an arbitrary server/UI duty status value to one of the canonical
/// strings, or null when it cannot be recognized. Tolerant of case, spaces,
/// hyphens and camelCase; accepts the alias on_duty -> available (reading only).
String? normalizeDutyStatus(Object? value) {
  if (value == null) return null;
  var raw = value.toString().trim();
  if (raw.isEmpty) return null;
  if (raw.contains('.')) raw = raw.substring(raw.lastIndexOf('.') + 1);
  final snake = raw.replaceAllMapped(
      RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}');
  final key = snake
      .toLowerCase()
      .replaceAll(RegExp(r'[\s\-]+'), '_')
      .replaceAll(RegExp(r'[^a-z0-9_]+'), '')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_|_$'), '');
  switch (key) {
    case 'available':
    case 'on_duty':
    case 'onduty':
      return dutyAvailable;
    case 'on_mission':
    case 'onmission':
    case 'mission':
      return dutyOnMission;
    case 'off_duty':
    case 'offduty':
      return dutyOffDuty;
    default:
      return null;
  }
}

/// Error that carries a message safe to show to the user.
class ApiException implements Exception {
  final String message;
  final int? statusCode;
  final Map<String, dynamic>? errors;
  const ApiException(this.message, [this.statusCode, this.errors]);

  @override
  String toString() => message;
}

class AppUser {
  final int id;
  final String name;
  final String role; // citizen or responder
  final String responderStatus; // none | pending | approved | rejected
  final String? dutyStatus; // responder duty status from the server profile
  final bool mustChangePassword;
  const AppUser({
    required this.id,
    required this.name,
    required this.role,
    this.responderStatus = 'none',
    this.dutyStatus,
    this.mustChangePassword = false,
  });

  factory AppUser.fromJson(Map<String, dynamic> j) {
    final responder = j['responder'] is Map
        ? Map<String, dynamic>.from(j['responder'] as Map)
        : null;
    final dutyRaw = j['duty_status'] ??
        j['dutyStatus'] ??
        j['responder_duty_status'] ??
        responder?['duty_status'] ??
        responder?['dutyStatus'];
    return AppUser(
      id: (j['id'] as num).toInt(),
      name: j['name'].toString(),
      role: (j['role'] ?? 'citizen').toString(),
      responderStatus: (j['responder_status'] ?? 'none').toString().toLowerCase(),
      dutyStatus: dutyRaw?.toString(),
      mustChangePassword: j['must_change_password'] == true || j['must_change_password'] == 1,
    );
  }

  bool get pendingApproval => responderStatus == 'pending';
  bool get rejectedApproval => responderStatus == 'rejected';

  /// Only an approved responder gets the responder home screen.
  bool get isApprovedResponder => role == 'responder' && responderStatus == 'approved';

  AppUser copyWith({String? dutyStatus, bool? mustChangePassword}) => AppUser(
        id: id,
        name: name,
        role: role,
        responderStatus: responderStatus,
        dutyStatus: dutyStatus ?? this.dutyStatus,
        mustChangePassword: mustChangePassword ?? this.mustChangePassword,
      );
}

const statusSteps = ['new', 'verified', 'dispatched', 'en_route', 'on_scene', 'transported', 'resolved'];

const statusLabels = {
  'new': 'Report received',
  'verified': 'Verified by CDRMMO',
  'dispatched': 'Team dispatched',
  'en_route': 'Team en route',
  'on_scene': 'Team on scene',
  'transported': 'Patient transported',
  'resolved': 'Resolved',
  'cancelled': 'Cancelled',
};

const accidentTypes = {
  'motorcycle_collision': 'Motorcycle collision',
  'vehicle_collision': 'Vehicle collision',
  'pedestrian_hit': 'Pedestrian hit',
  'hit_and_run': 'Hit-and-run',
  'other': 'Other',
};

const severities = {
  'minor': 'Minor',
  'serious': 'Serious',
  'life_threatening': 'Life-threatening',
};

class Incident {
  final int id;
  final String referenceNo;
  final String accidentType;
  final String? severity;
  final String status;
  final double latitude;
  final double longitude;
  final String? sceneLocation;
  final String? callerPhone;
  final bool isSos;
  final DateTime createdAt;

  // Full report details, sent only to the reporter, the accepted responder and
  // the operations centre. The limited alert payload leaves these empty.
  final String? callerName;
  final String? approximateLocation;
  final String? description;
  final String? voiceTranscript;
  final String? photoUrl;
  final String? voiceUrl;
  final List<String> suggestedEquipment;
  final int? patientsCount;

  // The accepted responder and their latest live position (GET /incidents/{id}).
  final String? responderName;
  final String? responderPhone;
  final double? responderLatitude;
  final double? responderLongitude;
  final double? responderHeading;
  final double? responderSpeed;
  final DateTime? responderLocationAt;

  // The hospital the patient is being taken to (transported/resolved only).
  final String? hospitalName;
  final double? hospitalLatitude;
  final double? hospitalLongitude;

  // Whether a patient care report has already been submitted for this incident.
  final bool hasPcr;

  // GPS accuracy (metres) the citizen's phone reported for the incident
  // coordinates, when the server sends it.
  final double? locationAccuracy;

  // Id of the responder assigned to this incident (when the server sends it),
  // used to decide whether the current responder may add scene photos.
  final int? responderId;

  // When the incident was resolved (if known), for the 2-hour photo window.
  final DateTime? resolvedAt;

  // Responder scene documentation photos. Citizens do not receive this.
  final List<IncidentPhoto> documentationPhotos;

  // People hurt (0-99). Null means the count is unknown; the server may send
  // it as an int or as a numeric string.
  final int? casualtiesCount;

  // The receiving hospital record (id and address alongside hospitalName) and
  // the server's disposition sentence shown to the reporting citizen.
  final int? hospitalId;
  final String? hospitalAddress;
  final String? disposition;

  const Incident({
    required this.id,
    required this.referenceNo,
    required this.accidentType,
    required this.severity,
    required this.status,
    required this.latitude,
    required this.longitude,
    required this.sceneLocation,
    required this.callerPhone,
    required this.isSos,
    required this.createdAt,
    this.callerName,
    this.approximateLocation,
    this.description,
    this.voiceTranscript,
    this.photoUrl,
    this.voiceUrl,
    this.suggestedEquipment = const [],
    this.patientsCount,
    this.responderName,
    this.responderPhone,
    this.responderLatitude,
    this.responderLongitude,
    this.responderHeading,
    this.responderSpeed,
    this.responderLocationAt,
    this.hospitalName,
    this.hospitalLatitude,
    this.hospitalLongitude,
    this.hasPcr = false,
    this.locationAccuracy,
    this.responderId,
    this.resolvedAt,
    this.documentationPhotos = const [],
    this.casualtiesCount,
    this.hospitalId,
    this.hospitalAddress,
    this.disposition,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'reference_no': referenceNo,
        'accident_type': accidentType,
        'severity': severity,
        'status': status,
        'latitude': latitude,
        'longitude': longitude,
        'scene_location': sceneLocation,
        'caller_phone': callerPhone,
        'is_sos': isSos,
        'reported_at': createdAt.toIso8601String(),
        'caller_name': callerName,
        'approximate_location': approximateLocation,
        'description': description,
        'voice_transcript': voiceTranscript,
        'photo_url': photoUrl,
        'voice_url': voiceUrl,
        'suggested_equipment': suggestedEquipment,
        'patients_count': patientsCount,
        'responder': {
          'name': responderName,
          'phone': responderPhone,
          'latitude': responderLatitude,
          'longitude': responderLongitude,
          'heading': responderHeading,
          'speed': responderSpeed,
          'location_updated_at': responderLocationAt?.toIso8601String(),
        },
        'hospital': {
          'id': hospitalId,
          'name': hospitalName,
          'address': hospitalAddress,
          'latitude': hospitalLatitude,
          'longitude': hospitalLongitude,
        },
        'casualties_count': casualtiesCount,
        'disposition': disposition,
        'has_pcr': hasPcr,
        'location_accuracy': locationAccuracy,
        'responder_id': responderId,
        'resolved_at': resolvedAt?.toIso8601String(),
        'documentation_photos': documentationPhotos.map((p) => p.toJson()).toList(),
      };

  bool get hasResponder =>
      responderName != null || responderPhone != null || responderLatitude != null;

      Incident copyWith({
        String? status,
        bool? hasPcr,
        int? responderId,
        DateTime? resolvedAt,
        List<IncidentPhoto>? documentationPhotos,
        int? casualtiesCount,
        int? hospitalId,
        String? hospitalName,
        String? hospitalAddress,
        String? disposition,
      }) =>
          Incident(
        id: id,
        referenceNo: referenceNo,
        accidentType: accidentType,
        severity: severity,
        status: status ?? this.status,
        latitude: latitude,
        longitude: longitude,
        sceneLocation: sceneLocation,
        callerPhone: callerPhone,
        isSos: isSos,
        createdAt: createdAt,
        callerName: callerName,
        approximateLocation: approximateLocation,
        description: description,
        voiceTranscript: voiceTranscript,
        photoUrl: photoUrl,
        voiceUrl: voiceUrl,
        suggestedEquipment: suggestedEquipment,
        patientsCount: patientsCount,
        responderName: responderName,
        responderPhone: responderPhone,
        responderLatitude: responderLatitude,
        responderLongitude: responderLongitude,
        responderHeading: responderHeading,
        responderSpeed: responderSpeed,
        responderLocationAt: responderLocationAt,
        hospitalLatitude: hospitalLatitude,
        hospitalLongitude: hospitalLongitude,
        hasPcr: hasPcr ?? this.hasPcr,
        locationAccuracy: locationAccuracy,
        responderId: responderId ?? this.responderId,
        resolvedAt: resolvedAt ?? this.resolvedAt,
        documentationPhotos: documentationPhotos ?? this.documentationPhotos,
        casualtiesCount: casualtiesCount ?? this.casualtiesCount,
        hospitalId: hospitalId ?? this.hospitalId,
        hospitalName: hospitalName ?? this.hospitalName,
        hospitalAddress: hospitalAddress ?? this.hospitalAddress,
        disposition: disposition ?? this.disposition,
      );

  // Laravel returns decimal columns as strings, so parse them with toString().
  // Accept the common coordinate key variants (latitude/lat, longitude/lng)
  // and incident-level responder/hospital coordinates as well as nested maps.
  factory Incident.fromJson(Map<String, dynamic> j) {
    final responder = j['responder'] is Map
        ? Map<String, dynamic>.from(j['responder'] as Map)
        : null;
    final hospital = j['hospital'] is Map
        ? Map<String, dynamic>.from(j['hospital'] as Map)
        : null;
    final incidentLat = _coord(j, const ['latitude', 'lat', 'location_latitude', 'location_lat']);
    final incidentLng = _coord(j, const ['longitude', 'lng', 'long', 'location_longitude', 'location_lng', 'location_long']);
    final responderLat = _coordOrNull(responder, const ['latitude', 'lat', 'location_latitude', 'location_lat']) ??
        _coordOrNull(j, const ['responder_latitude', 'responder_lat', 'responder_location_latitude', 'responder_location_lat']);
    final responderLng = _coordOrNull(responder, const ['longitude', 'lng', 'long', 'location_longitude', 'location_lng', 'location_long']) ??
        _coordOrNull(j, const ['responder_longitude', 'responder_lng', 'responder_location_longitude', 'responder_location_lng']);
    final hospitalLat = _coordOrNull(hospital, const ['latitude', 'lat', 'location_latitude', 'location_lat']) ??
        _coordOrNull(j, const ['hospital_latitude', 'hospital_lat']);
    final hospitalLng = _coordOrNull(hospital, const ['longitude', 'lng', 'long', 'location_longitude', 'location_lng', 'location_long']) ??
        _coordOrNull(j, const ['hospital_longitude', 'hospital_lng']);
    return Incident(
      id: (j['id'] as num).toInt(),
      referenceNo: j['reference_no']?.toString() ?? '#${j['id']}',
      accidentType: j['accident_type']?.toString() ?? 'other',
      severity: j['severity']?.toString(),
      status: j['status']?.toString() ?? 'new',
      latitude: incidentLat,
      longitude: incidentLng,
      sceneLocation: j['scene_location']?.toString(),
      callerPhone: j['caller_phone']?.toString(),
      isSos: j['is_sos'] == true || j['is_sos'] == 1,
      createdAt: DateTime.tryParse(j['reported_at']?.toString() ?? '') ?? DateTime.now(),
      callerName: j['caller_name']?.toString(),
      approximateLocation: j['approximate_location']?.toString(),
      description: j['description']?.toString(),
      voiceTranscript: j['voice_transcript']?.toString(),
      photoUrl: j['photo_url']?.toString(),
      voiceUrl: j['voice_url']?.toString(),
      suggestedEquipment: (j['suggested_equipment'] as List?)
              ?.map((e) => e.toString())
              .toList(growable: false) ??
          const [],
      patientsCount: _asInt(j['patients_count']),
      responderName: responder?['name']?.toString() ?? j['responder_name']?.toString(),
      responderPhone: responder?['phone']?.toString() ?? j['responder_phone']?.toString(),
      responderLatitude: responderLat,
      responderLongitude: responderLng,
      responderHeading: _asDouble(responder?['heading']) ?? _asDouble(j['responder_heading']),
      responderSpeed: _asDouble(responder?['speed']) ?? _asDouble(j['responder_speed']),
      responderLocationAt: DateTime.tryParse(
          (responder?['location_updated_at'] ??
                  responder?['updated_at'] ??
                  j['responder_location_updated_at'] ??
                  j['responder_location_at'])
              ?.toString() ??
          ''),
      hospitalName: hospital?['name']?.toString() ??
          (j['hospital'] is String ? j['hospital'].toString() : null) ??
          j['hospital_name']?.toString(),
      hospitalLatitude: hospitalLat,
      hospitalLongitude: hospitalLng,
      hasPcr: j['has_pcr'] == true || j['has_pcr'] == 1,
      locationAccuracy: _asDouble(j['location_accuracy']) ??
          _asDouble(j['locationAccuracy']) ??
          _asDouble(j['accuracy']),
      responderId: _asInt(responder?['id']) ??
          _asInt(j['responder_id']) ??
          _asInt(j['assigned_responder_id']) ??
          _asInt(j['accepted_by']),
      resolvedAt: DateTime.tryParse(
          (j['resolved_at'] ?? j['resolvedAt'])?.toString() ?? ''),
      documentationPhotos: _parseIncidentPhotos(j['documentation_photos'] ?? j['photos']),
      casualtiesCount: _asInt(j['casualties_count']) ?? _asInt(j['casualtiesCount']),
      hospitalId: _asInt(hospital?['id']) ?? _asInt(j['hospital_id']),
      hospitalAddress: hospital?['address']?.toString() ??
          j['hospital_address']?.toString(),
      disposition: j['disposition']?.toString(),
    );
  }
}

/// The answer to POST /incidents. Usually a brand-new incident, but when the
/// citizen already has an active report, or an active report exists within
/// about 150 m, the server answers `duplicate: true` with that incident
/// instead of creating a new one.
class IncidentSubmission {
  final Incident incident;
  final bool duplicate;
  final String? message;
  final String? responderStatus;
  final String? responderName;
  final double? etaSeconds;
  final String? etaText;

  const IncidentSubmission({
    required this.incident,
    this.duplicate = false,
    this.message,
    this.responderStatus,
    this.responderName,
    this.etaSeconds,
    this.etaText,
  });

  /// The ETA in words: the server's own text when it sent one, otherwise
  /// computed from the seconds it reported. Null when there is no ETA.
  String? get etaLabel {
    final text = etaText;
    if (text != null && text.trim().isNotEmpty) return text.trim();
    final seconds = etaSeconds;
    if (seconds == null || seconds <= 0) return null;
    final minutes = (seconds / 60).ceil();
    return minutes <= 1 ? 'About 1 min' : 'About $minutes min';
  }

  /// The accepted responder's name, from the answer or the incident itself.
  String? get responder => responderName ?? incident.responderName;

  /// True while the existing incident is still being handled.
  bool get incidentActive =>
      incident.status != 'resolved' && incident.status != 'cancelled';

  factory IncidentSubmission.fromJson(Map<String, dynamic> j) {
    final incidentMap = j['incident'] is Map
        ? Map<String, dynamic>.from(j['incident'] as Map)
        : j;
    final responder = j['responder'] is Map
        ? Map<String, dynamic>.from(j['responder'] as Map)
        : (incidentMap['responder'] is Map
            ? Map<String, dynamic>.from(incidentMap['responder'] as Map)
            : null);
    final etaMinutes =
        _asDouble(j['eta_minutes']) ?? _asDouble(responder?['eta_minutes']);
    final etaSeconds = _asDouble(j['eta_seconds']) ??
        _asDouble(responder?['eta_seconds']) ??
        (etaMinutes == null ? null : etaMinutes * 60);
    final eta = j['eta_text'] ?? j['eta'] ?? responder?['eta'];
    return IncidentSubmission(
      incident: Incident.fromJson(incidentMap),
      duplicate: j['duplicate'] == true || j['duplicate'] == 1,
      message: j['message']?.toString(),
      responderStatus:
          (j['responder_status'] ?? incidentMap['status'])?.toString(),
      responderName:
          j['responder_name']?.toString() ?? responder?['name']?.toString(),
      etaSeconds: etaSeconds,
      etaText: eta is String && eta.trim().isNotEmpty ? eta.trim() : null,
    );
  }
}

double? _asDouble(Object? value) =>
    value == null ? null : double.tryParse(value.toString());

double _coord(Map<String, dynamic>? m, List<String> keys) {
  if (m == null) return 0;
  for (final k in keys) {
    final v = _asDouble(m[k]);
    if (v != null) return v;
  }
  return 0;
}

double? _coordOrNull(Map<String, dynamic>? m, List<String> keys) {
  if (m == null) return null;
  for (final k in keys) {
    final v = _asDouble(m[k]);
    if (v != null) return v;
  }
  return null;
}

int? _asInt(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  return int.tryParse(value.toString());
}

class Advisory {
  final int id;
  final String title;
  final String message;
  final String severity; // info | warning | critical
  final int? barangayId;
  final String? barangay; // may be a string or null
  final String? barangayName;
  final DateTime? publishedAt;
  final DateTime? expiresAt;
  final bool isActive;

  const Advisory({
    required this.id,
    required this.title,
    required this.message,
    required this.severity,
    this.barangayId,
    this.barangay,
    this.barangayName,
    this.publishedAt,
    this.expiresAt,
    this.isActive = true,
  });

  /// Display name for the affected area, or null when it applies everywhere.
  String? get areaName =>
      (barangayName != null && barangayName!.trim().isNotEmpty)
          ? barangayName!.trim()
          : ((barangay != null && barangay!.trim().isNotEmpty)
              ? barangay!.trim()
              : null);

  factory Advisory.fromJson(Map<String, dynamic> j) => Advisory(
        id: (j['id'] as num).toInt(),
        title: j['title']?.toString() ?? '',
        message: j['message']?.toString() ?? '',
        severity: (j['severity'] ?? 'info').toString().toLowerCase(),
        barangayId: _asInt(j['barangay_id']),
        barangay: j['barangay']?.toString(),
        barangayName: j['barangay_name']?.toString(),
        publishedAt: DateTime.tryParse(j['published_at']?.toString() ?? ''),
        expiresAt: DateTime.tryParse(j['expires_at']?.toString() ?? ''),
        isActive: j['is_active'] == null
            ? true
            : (j['is_active'] == true || j['is_active'] == 1),
      );
}


/// A responder scene documentation photo returned by the API.
class IncidentPhoto {
  final int id;
  final String url;
  final String? caption;
  final DateTime? takenAt;
  final int? uploadedById;
  final String? uploadedByName;
  final DateTime? createdAt;

  const IncidentPhoto({
    required this.id,
    required this.url,
    this.caption,
    this.takenAt,
    this.uploadedById,
    this.uploadedByName,
    this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'url': url,
        'caption': caption,
        'taken_at': takenAt?.toIso8601String(),
        'uploaded_by': uploadedById ?? uploadedByName,
        'created_at': createdAt?.toIso8601String(),
      };

  factory IncidentPhoto.fromJson(Map<String, dynamic> j) {
    final ub = j['uploaded_by'] ?? j['uploadedBy'] ?? j['user'];
    int? uid;
    String? uname;
    if (ub is num) {
      uid = ub.toInt();
    } else if (ub is Map) {
      final m = Map<String, dynamic>.from(ub);
      uid = _asInt(m['id']);
      uname = m['name']?.toString();
    } else if (ub is String) {
      uid = int.tryParse(ub);
      if (uid == null) uname = ub;
    }
    return IncidentPhoto(
      id: _asInt(j['id']) ?? 0,
      url: (j['url'] ?? j['photo_url'] ?? j['path'])?.toString() ?? '',
      caption: j['caption']?.toString(),
      takenAt: DateTime.tryParse((j['taken_at'] ?? j['takenAt'])?.toString() ?? ''),
      uploadedById: uid,
      uploadedByName: uname ?? j['uploaded_by_name']?.toString(),
      createdAt: DateTime.tryParse((j['created_at'] ?? j['createdAt'])?.toString() ?? ''),
    );
  }
}

/// The responder's alert queue together with the duty status the server sent
/// alongside it. Tolerant of every shape the endpoint has used:
///   {"alerts":[...], "duty_status":"available", "on_duty":true}
///   {"data":{"alerts":[...], ...}}   (envelope)
///   [...]                            (older bare list, no duty information)
class ResponderAlerts {
  final List<Incident> alerts;

  /// Canonical status (available, on_mission, off_duty) when the server sent
  /// one, otherwise null.
  final String? dutyStatus;

  /// The server's on_duty flag, when it sent one.
  final bool? onDuty;

  const ResponderAlerts(this.alerts, {this.dutyStatus, this.onDuty});

  /// True when the response itself says this responder is off duty.
  bool get offDuty => dutyStatus == dutyOffDuty || onDuty == false;

  factory ResponderAlerts.fromJson(Object? data) {
    dynamic body = data;
    if (body is Map && body['data'] is Map) body = body['data'];
    if (body is List) return ResponderAlerts(_incidentsIn(body));
    if (body is! Map) return const ResponderAlerts(<Incident>[]);
    final map = Map<String, dynamic>.from(body);
    final raw = map['alerts'] ?? map['incidents'] ?? map['data'] ?? map['results'];
    return ResponderAlerts(
      raw is List ? _incidentsIn(raw) : const <Incident>[],
      dutyStatus: normalizeDutyStatus(
          map['duty_status'] ?? map['dutyStatus'] ?? map['responder_duty_status']),
      onDuty: _boolOrNull(map['on_duty'] ?? map['onDuty']),
    );
  }
}

List<Incident> _incidentsIn(List<dynamic> raw) {
  final out = <Incident>[];
  for (final e in raw) {
    if (e is! Map) continue;
    try {
      out.add(Incident.fromJson(Map<String, dynamic>.from(e)));
    } catch (_) {
      // Skip one malformed alert instead of losing the whole queue.
    }
  }
  return out;
}

bool? _boolOrNull(Object? value) {
  if (value == null) return null;
  if (value is bool) return value;
  final s = value.toString().trim().toLowerCase();
  if (s == 'true' || s == '1' || s == 'yes') return true;
  if (s == 'false' || s == '0' || s == 'no') return false;
  return null;
}

List<IncidentPhoto> _parseIncidentPhotos(Object? value) {
  if (value is! List) return const [];
  final out = <IncidentPhoto>[];
  for (final e in value) {
    try {
      if (e is! Map) continue;
      out.add(IncidentPhoto.fromJson(Map<String, dynamic>.from(e)));
    } catch (_) {
      // Skip a single malformed item.
    }
  }
  return out;
}
