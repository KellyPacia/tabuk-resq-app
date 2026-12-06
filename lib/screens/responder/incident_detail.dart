import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../config.dart';
import '../../models.dart';
import '../../state.dart';
import '../../services/api.dart';
import '../../services/distance_display.dart';
import '../../services/location.dart';
import '../../services/responder_tracker.dart';
import '../../services/route_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../theme.dart';
import '../../app_navigator.dart';
import '../../widgets/common.dart';
import 'location_sharing_screen.dart';
import 'navigation_screen.dart';
import 'pcr_screen.dart';

/// One alert: map, full citizen report, status actions and the link to the PCR.
class IncidentDetail extends StatefulWidget {
  final Incident incident;
  const IncidentDetail({super.key, required this.incident});
  @override
  State<IncidentDetail> createState() => _IncidentDetailState();
}

class _IncidentDetailState extends State<IncidentDetail> {
  late Incident _incident = widget.incident;
  late String status = widget.incident.status;
  late final ValueNotifier<String> _status = ValueNotifier(widget.incident.status);
  final ValueNotifier<Map<String, Object>?> _hospital = ValueNotifier(null);
  final MapController _mapCtrl = MapController();
  bool _mapReady = false;
  final Set<String> _checkedEquipment = {};
  bool busy = false;
  bool _casualtiesSaving = false;
  bool _hospitalSaving = false;
  bool _loadingDetails = false;
  String? _detailsError;

  List<IncidentPhoto> _photos = [];
  bool _photosLoading = false;
  String? _photosError;

  // Road distance to the incident, filled in only when it is 300 m or more;
  // closer than that the straight-line distance is shown instead.
  double? _routeMeters;
  double? _routeSeconds;
  String? _distanceRouteKey;
  DateTime? _distanceRouteAt;
  bool _distanceLoading = false;

  // The incident is assigned to this responder from acceptance (dispatched)
  // through transport; location sharing stops at resolved/cancelled.
  static const _trackingStatuses = {'dispatched', 'en_route', 'on_scene', 'transported'};
  static const _fullStatuses = {..._trackingStatuses, 'resolved', 'cancelled'};

  @override
  void initState() {
    super.initState();
    _photos = widget.incident.documentationPhotos;
    ResponderLocationTracker.instance.addListener(_onResponderFix);
    if (_trackingStatuses.contains(_incident.status)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadAcceptedIncident());
    }
  }

  void _onResponderFix() {
    if (!mounted || !_trackingStatuses.contains(status)) return;
    unawaited(_refreshDistance());
  }

  /// Keeps the displayed distance current. Under 300 m the straight line is
  /// shown as it is, so no routing request is made and none is needed.
  Future<void> _refreshDistance() async {
    final fix = ResponderLocationTracker.instance.lastPosition;
    if (fix == null) return;
    final from = LatLng(fix.latitude, fix.longitude);
    final to = LatLng(_incident.latitude, _incident.longitude);
    final straight = const Distance().as(LengthUnit.Meter, from, to).toDouble();
    if (straight < kRoadDistanceThreshold) {
      _distanceRouteKey = null;
      _distanceRouteAt = null;
      if ((_routeMeters != null || _routeSeconds != null) && mounted) {
        setState(() {
          _routeMeters = null;
          _routeSeconds = null;
        });
      }
      return;
    }
    final key = '${from.latitude.toStringAsFixed(4)},${from.longitude.toStringAsFixed(4)}';
    final now = DateTime.now();
    if (key == _distanceRouteKey &&
        _distanceRouteAt != null &&
        now.difference(_distanceRouteAt!) < const Duration(seconds: 25)) {
      return;
    }
    if (_distanceLoading) return;
    _distanceLoading = true;
    try {
      final route = await RouteService.driving(from, to);
      if (!mounted) return;
      setState(() {
        _routeMeters = route.distanceMeters;
        _routeSeconds = route.durationSeconds;
      });
      _distanceRouteKey = key;
      _distanceRouteAt = DateTime.now();
    } catch (_) {
      // Keep the last known distance; the next GPS fix tries again.
    } finally {
      _distanceLoading = false;
    }
  }

  /// Runs as soon as an accepted incident opens: fetch the full citizen report
  /// the limited alert payload did not include, then start live sharing.
  Future<void> _loadAcceptedIncident() async {
    // Start live sharing immediately; the full report can arrive alongside it.
    unawaited(_loadFullDetails());
    await _startTracking();
  }

  Future<void> _loadFullDetails() async {
    if (!mounted || _loadingDetails) return;
    setState(() {
      _loadingDetails = true;
      _detailsError = null;
    });
    try {
      final full = await Api.instance.getIncident(_incident.id);
      if (!mounted) return;
      setState(() {
        _incident = full;
        _photos = full.documentationPhotos;
        if (!busy) {
          status = full.status;
          _status.value = full.status;
        }
        _loadingDetails = false;
      });
      if (_mapReady) {
        // Follow the exact coordinates once the full report arrives.
        _mapCtrl.move(LatLng(full.latitude, full.longitude), _mapCtrl.camera.zoom);
      }
      if (status == 'resolved' || status == 'cancelled') {
        final tracker = ResponderLocationTracker.instance;
        if (tracker.active && tracker.incidentId == full.id) {
          await tracker.stop();
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingDetails = false;
        _detailsError = errorText(e);
      });
    }
  }

  Future<void> _loadPhotos() async {
    setState(() {
      _photosLoading = true;
      _photosError = null;
    });
    try {
      final list = await Api.instance.getIncidentPhotos(_incident.id);
      if (!mounted) return;
      setState(() {
        _photos = list;
        _photosLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _photosError = errorText(e);
        _photosLoading = false;
      });
    }
  }

  bool get _recentlyResolved {
    final r = _incident.resolvedAt;
    if (r == null) return true;
    return DateTime.now().difference(r) <= const Duration(hours: 2);
  }

  bool get _canAddPhoto {
    final user = context.read<AuthState>().user;
    if (user == null || !user.isApprovedResponder) return false;
    final assignedId = _incident.responderId;
    if (assignedId != null && assignedId != user.id) return false;
    final allowedStatus =
        {'dispatched', 'en_route', 'on_scene', 'transported'}.contains(status) ||
            (status == 'resolved' && _recentlyResolved);
    return allowedStatus;
  }

  /// True for the responder who answered this alert, while the case is live:
  /// the casualty count and receiving hospital can only be changed then.
  bool get _canEditCase {
    final user = context.read<AuthState>().user;
    if (user == null || !user.isApprovedResponder) return false;
    final assignedId = _incident.responderId;
    if (assignedId != null && assignedId != user.id) return false;
    return _trackingStatuses.contains(status);
  }

  /// The hospital already chosen for this case: a pick made in this session,
  /// else the one the server has stored.
  int? get _hospitalId {
    final current = _hospital.value;
    final raw = current?['id'];
    final parsed = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
    return parsed ?? _incident.hospitalId;
  }

  String? get _hospitalLabel {
    final name = _hospital.value?['name'] as String? ?? _incident.hospitalName;
    if (name == null || name.trim().isEmpty) return null;
    return name.trim();
  }

  /// Asks how many people are hurt and PATCHes the count.
  Future<void> _editCasualties() async {
    if (_casualtiesSaving) return;
    final updated = await showDialog<int>(
      context: context,
      builder: (_) => _CasualtiesDialog(initial: _incident.casualtiesCount),
    );
    if (updated == null || !mounted) return;
    setState(() => _casualtiesSaving = true);
    try {
      await Api.instance.setCasualties(_incident.id, updated);
      if (!mounted) return;
      setState(() => _incident = _incident.copyWith(casualtiesCount: updated));
      showMsg(context, 'Casualties updated');
      await _loadFullDetails();
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    } finally {
      if (mounted) setState(() => _casualtiesSaving = false);
    }
  }

  /// Picks the receiving hospital ahead of completion and PATCHes it.
  Future<void> _setHospital() async {
    if (_hospitalSaving || busy) return;
    final previous = _hospital.value;
    final choice =
        await _pickHospital(initialId: _hospitalId, forCompletion: false);
    final id = choice?.id;
    if (id == null || !mounted) return;
    setState(() => _hospitalSaving = true);
    try {
      await Api.instance.setHospital(_incident.id, id);
      if (!mounted) return;
      final name = choice?.name;
      if (name != null) _hospital.value = {'id': id, 'name': name};
      setState(() =>
          _incident = _incident.copyWith(hospitalId: id, hospitalName: name));
      showMsg(
        context,
        name == null ? 'Receiving hospital set' : 'Receiving hospital set to $name',
      );
      await _loadFullDetails();
    } catch (e) {
      if (mounted) {
        _hospital.value = previous;
        showMsg(context, errorText(e));
      }
    } finally {
      if (mounted) setState(() => _hospitalSaving = false);
    }
  }

  Widget _editableRow(
          IconData icon, String label, String value, VoidCallback? onEdit) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: kMute),
          const SizedBox(width: 8),
          SizedBox(
            width: 112,
            child: Text(label, style: const TextStyle(fontSize: 12, color: kMute)),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(color: kNavy, fontWeight: FontWeight.w600, height: 1.3),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(48, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: onEdit,
            child: const Text('Edit'),
          ),
        ]),
      );

  Future<void> _openAddPhotoSheet() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined),
              title: const Text('Take photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;
    final picked = await ImagePicker().pickImage(
      source: source,
      maxWidth: 1600,
      imageQuality: 80,
    );
    if (picked == null || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PhotoUploadDialog(
        incidentId: _incident.id,
        file: picked,
      ),
    );
    if (ok == true && mounted) {
      await _loadPhotos();
      if (mounted) showMsg(context, 'Photo added');
    }
  }

  Future<void> _deletePhoto(IncidentPhoto photo) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete photo?'),
        content: const Text('This photo will be removed from the incident.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      await Api.instance.deleteIncidentPhoto(_incident.id, photo.id);
      if (!mounted) return;
      await _loadPhotos();
      if (mounted) showMsg(context, 'Photo deleted');
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    }
  }

  Future<void> _startTracking() async {
    if (!mounted) return;
    final tracker = ResponderLocationTracker.instance;
    if (tracker.active && tracker.incidentId == _incident.id) return;

    final permission = await Geolocator.checkPermission();
    if (permission != LocationPermission.always) {
      if (!mounted) return;
      await requestLocationSharing(context, referenceNo: _incident.referenceNo);
      final after = await Geolocator.checkPermission();
      if (after == LocationPermission.denied ||
          after == LocationPermission.deniedForever) {
        return;
      }
    }
    if (!_trackingStatuses.contains(status)) return;

    try {
      await tracker.start(_incident.id);
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    }
  }

  Future<void> _advance(String next) async {
    if (busy) return;
    // Resolving completes the case: confirm, choose the hospital when one is
    // needed (it is optional, e.g. when no transport takes place), send
    // resolved, stop tracking, prompt for the PCR and return home.
    if (next == 'resolved') {
      if (!await _confirmComplete()) return;
      if (!mounted) return;
      int? picked = _hospitalId;
      if (picked == null) {
        final choice = await _pickHospital();
        // Dismissing the picker cancels completion; "Complete without a
        // hospital" comes back with no id.
        if (choice == null || !mounted) return;
        picked = choice.id;
      }
      setState(() => busy = true);
      try {
        // Only a chosen hospital is sent; otherwise the body is just the status.
        await Api.instance.updateStatus(_incident.id, status: 'resolved', hospitalId: picked);
        if (!mounted) return;
        final hospitalName = (_hospital.value?['name'] as String?) ??
            _incident.hospitalName;
        setState(() {
          status = 'resolved';
          _incident = _incident.copyWith(status: 'resolved');
        });
        _status.value = 'resolved';
        await ResponderLocationTracker.instance.stop();
        final incidentForPcr = _incident;
        final pcrDone = await _isPcrSubmitted(incidentForPcr.id);
        if (!pcrDone) await _addPendingPcr(incidentForPcr);
        if (!mounted) return;
        final nav = Navigator.of(context);
        final messenger = ScaffoldMessenger.of(context);
        nav.popUntil((route) => route.isFirst);
        messenger.showSnackBar(SnackBar(
          content: Text(hospitalName == null || hospitalName.isEmpty
              ? 'Case closed.'
              : 'Case closed. Patient taken to $hospitalName.'),
          action: pcrDone
              ? null
              : SnackBarAction(
                  label: 'Fill PCR',
                  onPressed: () {
                    final nav = navigatorKey.currentState;
                    if (nav == null) return;
                    nav.push(MaterialPageRoute(
                      builder: (_) => PcrScreen(incident: incidentForPcr),
                    ));
                  },
                ),
        ));
      } catch (e) {
        if (mounted) showMsg(context, errorText(e));
      } finally {
        if (mounted) setState(() => busy = false);
      }
      return;
    }
    setState(() => busy = true);
    try {
      await Api.instance.updateStatus(_incident.id, status: next);
      if (!mounted) return;
      setState(() {
        status = next;
        _incident = _incident.copyWith(status: next);
      });
      _status.value = next;
      if (next == 'resolved' || next == 'cancelled') {
        await ResponderLocationTracker.instance.stop();
      } else if (_trackingStatuses.contains(next)) {
        unawaited(_startTracking());
      }
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> _isPcrSubmitted(int id) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('pcr_submitted_$id') ?? false;
  }

  Future<void> _addPendingPcr(Incident inc) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('pending_pcr');
    final list = <dynamic>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        list.addAll(jsonDecode(raw) as List<dynamic>);
      } catch (_) {}
    }
    list.removeWhere((e) => e is Map && (e['id'] as num?)?.toInt() == inc.id);
    list.add({
      'id': inc.id,
      'referenceNo': inc.referenceNo,
      'accidentType': inc.accidentType,
      'createdAt': inc.createdAt.toIso8601String(),
    });
    await prefs.setString('pending_pcr', jsonEncode(list));
  }

  /// Asks for confirmation before the case is completed.
  Future<bool> _confirmComplete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Complete this case?'),
        content: const Text('You will be asked to fill the PCR.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Complete'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  /// Lets the responder choose the receiving hospital. It is optional: the
  /// sheet returns no id for "Complete without a hospital", and null when it
  /// is dismissed (which cancels completion).
  Future<_HospitalChoice?> _pickHospital({int? initialId, bool forCompletion = true}) async {
    Position? pos;
    try {
      pos = await getPosition();
    } catch (e) {
      // No position, so no nearest list: the case can still be completed.
      if (mounted) showMsg(context, errorText(e));
      return const _HospitalChoice();
    }
    if (!mounted) return null;
    final lat = pos.latitude;
    final lng = pos.longitude;

    return showModalBottomSheet<_HospitalChoice>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _HospitalPickerSheet(
        lat: lat,
        lng: lng,
        initialId: initialId,
        forCompletion: forCompletion,
        onSelected: (h) => _hospital.value = h,
      ),
    );
  }

  /// Opens the in-app map; nothing is handed off to an external map app.
  void openNavigation() => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => NavigationScreen(
            incident: _incident,
            status: _status,
            hospital: _hospital,
          ),
        ),
      );

  bool _hasFullData(Incident i) =>
      i.callerName != null ||
      i.callerPhone != null ||
      i.description != null ||
      i.photoUrl != null ||
      i.voiceUrl != null ||
      i.voiceTranscript != null ||
      i.suggestedEquipment.isNotEmpty ||
      i.patientsCount != null;

  String _mediaUrl(String raw) {
    final trimmed = raw.trim();
    final uri = Uri.tryParse(trimmed);
    final base = Uri.tryParse(apiBaseUrl);
    if (uri == null || base == null) return trimmed;
    if (!uri.hasScheme) {
      if (trimmed.startsWith('/')) return '${base.origin}$trimmed';
      final basePath = base.path.endsWith('/') ? base.path : '${base.path}/';
      return base
          .replace(
            path: '$basePath${uri.path.replaceFirst(RegExp(r'^/+'), '')}',
            query: uri.hasQuery ? uri.query : null,
          )
          .toString();
    }
    // The API may build media URLs from APP_URL. When that is loopback (or the
    // emulator alias), use the same origin the app already talks to.
    if (uri.host == 'localhost' ||
        uri.host == '127.0.0.1' ||
        uri.host == '10.0.2.2') {
      return Uri(
        scheme: base.scheme,
        host: base.host,
        port: base.hasPort ? base.port : null,
        path: uri.path,
        query: uri.hasQuery ? uri.query : null,
      ).toString();
    }
    return trimmed;
  }

  String _formatTime(DateTime value) {
    final t = value.toLocal();
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final hour = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final minute = t.minute.toString().padLeft(2, '0');
    final period = t.hour < 12 ? 'AM' : 'PM';
    return '${months[t.month - 1]} ${t.day}, ${t.year} · $hour:$minute $period';
  }

  void _openPhoto(String url) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _PhotoViewer(
          url: url,
          headers: Api.instance.mediaHeaders,
        ),
      ),
    );
  }

  Widget _detailRow(IconData icon, String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: kMute),
          const SizedBox(width: 8),
          SizedBox(
            width: 112,
            child: Text(label, style: const TextStyle(fontSize: 12, color: kMute)),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(color: kNavy, fontWeight: FontWeight.w600, height: 1.3),
            ),
          ),
        ]),
      );

  Widget _limitedCard(Incident i) => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _detailRow(
              Icons.car_crash_outlined,
              'Type',
              accidentTypes[i.accidentType] ?? i.accidentType,
            ),
            _detailRow(
              Icons.warning_amber_outlined,
              'Severity',
              i.severity == null ? 'Not set' : severities[i.severity] ?? i.severity!,
            ),
            _detailRow(
              Icons.place_outlined,
              'Approximate location',
              i.approximateLocation ??
                  i.sceneLocation ??
                  '${i.latitude.toStringAsFixed(2)}, ${i.longitude.toStringAsFixed(2)}',
            ),
            const Divider(height: 20),
            const Text(
              'Accept this alert to see the reporter, photo, voice note and full report.',
              style: TextStyle(fontSize: 12, color: kMute),
            ),
          ]),
        ),
      );

  Widget _loadingCard() => Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: kRed),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text('Loading the full report...', style: TextStyle(color: kNavy)),
            ),
          ]),
        ),
      );

  Widget _fullReport(Incident i, Map<String, Object>? hospital) {
    final hospitalName = hospital?['name'] as String? ?? i.hospitalName;
    final phone = i.callerPhone?.trim();
    final hasPhone = phone != null && phone.isNotEmpty;
    final photoUrl = (i.photoUrl == null || i.photoUrl!.trim().isEmpty)
        ? null
        : _mediaUrl(i.photoUrl!);
    final voiceUrl = (i.voiceUrl == null || i.voiceUrl!.trim().isEmpty)
        ? null
        : _mediaUrl(i.voiceUrl!);
    final transcript = i.voiceTranscript?.trim();
    final hasTranscript = transcript != null && transcript.isNotEmpty;
    final equipment = i.suggestedEquipment;

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const CircleAvatar(
                backgroundColor: Color(0xFFFDE8EA),
                child: Icon(Icons.person, color: kRed),
              ),
              title: Text(
                i.callerName ?? 'Reporter',
                style: const TextStyle(fontWeight: FontWeight.w800, color: kNavy),
              ),
              subtitle: hasPhone ? Text(phone) : null,
              trailing: hasPhone
                  ? IconButton.filledTonal(
                      tooltip: 'Call reporter',
                      onPressed: () => callNumber(context, phone),
                      icon: const Icon(Icons.phone),
                    )
                  : null,
            ),
            const Divider(height: 12),
            _detailRow(
              Icons.car_crash_outlined,
              'Accident type',
              accidentTypes[i.accidentType] ?? i.accidentType,
            ),
            _detailRow(
              Icons.warning_amber_outlined,
              'Severity',
              i.severity == null ? 'Not set' : severities[i.severity] ?? i.severity!,
            ),
            _detailRow(
              Icons.groups_outlined,
              'People injured',
              i.patientsCount == null ? 'Not stated' : '${i.patientsCount}',
            ),
            if (_canEditCase)
              _editableRow(
                Icons.medical_information_outlined,
                'Casualties',
                i.casualtiesCount?.toString() ?? 'Unknown',
                _casualtiesSaving ? null : _editCasualties,
              )
            else
              _detailRow(
                Icons.medical_information_outlined,
                'Casualties',
                i.casualtiesCount?.toString() ?? 'Unknown',
              ),
            _detailRow(Icons.schedule, 'Reported', _formatTime(i.createdAt)),
            _detailRow(
              Icons.place_outlined,
              'Location',
              i.sceneLocation ??
                  i.approximateLocation ??
                  '${i.latitude.toStringAsFixed(5)}, ${i.longitude.toStringAsFixed(5)}',
            ),
            _detailRow(
              Icons.flag_outlined,
              'Status',
              statusLabels[status] ?? status,
            ),
            if (hospitalName != null)
              _detailRow(
                Icons.local_hospital_outlined,
                'Hospital',
                hospitalName,
              ),
            _detailRow(
              Icons.notes_outlined,
              'Description',
              (i.description == null || i.description!.trim().isEmpty)
                  ? 'No description provided'
                  : i.description!,
            ),
          ]),
        ),
      ),
      const SectionTitle('Photo'),
      if (photoUrl == null)
        const _EmptyReportItem(icon: Icons.photo_outlined, text: 'No photo provided')
      else
        _IncidentPhoto(
          url: photoUrl,
          headers: Api.instance.mediaHeaders,
          onTap: () => _openPhoto(photoUrl),
        ),
      const SectionTitle('Voice note'),
      if (voiceUrl != null)
        _IncidentVoice(key: ValueKey(voiceUrl), url: voiceUrl)
      else if (!hasTranscript)
        const _EmptyReportItem(icon: Icons.mic_none, text: 'No voice recording provided'),
      if (hasTranscript) ...[
        const SizedBox(height: 8),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFF4F6FA),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
              'Voice transcript',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kNavy),
            ),
            const SizedBox(height: 4),
            SelectableText(
              transcript,
              style: const TextStyle(color: kNavy, height: 1.35),
            ),
          ]),
        ),
      ],
      const SectionTitle('Suggested equipment'),
      if (equipment.isEmpty)
        const _EmptyReportItem(
          icon: Icons.medical_services_outlined,
          text: 'No equipment suggestions.',
        )
      else
        Card(
          child: Column(children: [
            for (final item in equipment)
              CheckboxListTile(
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                value: _checkedEquipment.contains(item),
                onChanged: (checked) => setState(() {
                  if (checked == true) {
                    _checkedEquipment.add(item);
                  } else {
                    _checkedEquipment.remove(item);
                  }
                }),
                title: Text(item, style: const TextStyle(color: kNavy)),
              ),
          ]),
        ),
      _sceneDocumentation(i),
    ]);
  }

  Widget _sceneDocumentation(Incident i) {
    final user = context.read<AuthState>().user;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionTitle('Scene documentation'),
      if (_photosLoading)
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: LinearProgressIndicator(minHeight: 2),
        )
      else if (_photosError != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            const Icon(Icons.error_outline, size: 18, color: kRed),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _photosError!,
                style: const TextStyle(fontSize: 12, color: kRed),
              ),
            ),
            TextButton(onPressed: _loadPhotos, child: const Text('Retry')),
          ]),
        )
      else if (_photos.isEmpty)
        const _EmptyReportItem(
          icon: Icons.photo_library_outlined,
          text: 'No scene photos yet.',
        )
      else
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
          ),
          itemCount: _photos.length,
          itemBuilder: (ctx, idx) {
            final p = _photos[idx];
            final url = _mediaUrl(p.url);
            final canDelete = user != null &&
                (p.uploadedById == null || p.uploadedById == user.id);
            return GestureDetector(
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => _ScenePhotoViewer(
                    url: url,
                    headers: Api.instance.mediaHeaders,
                    caption: p.caption,
                    canDelete: canDelete,
                    onDelete: canDelete ? () => _deletePhoto(p) : null,
                  ),
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(fit: StackFit.expand, children: [
                  _PhotoImage(url: url, headers: Api.instance.mediaHeaders, fit: BoxFit.cover),
                  if (canDelete)
                    Positioned(
                      top: 4,
                      right: 4,
                      child: Container(
                        decoration: const BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          iconSize: 16,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                          color: Colors.white,
                          icon: const Icon(Icons.close),
                          onPressed: () => _deletePhoto(p),
                        ),
                      ),
                    ),
                ]),
              ),
            );
          },
        ),
      if (_canAddPhoto) ...[
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: _openAddPhotoSheet,
          icon: const Icon(Icons.add_a_photo),
          label: const Text('Add photo'),
        ),
      ] else if (_photos.isNotEmpty) ...[
        const SizedBox(height: 6),
        const Text(
          'Read-only: only the assigned responder can add photos.',
          style: TextStyle(fontSize: 12, color: kMute),
        ),
      ],
    ]);
  }

  Widget step(String s, String label, {String? subtitle}) {
    final selected = status == s;
    final done = statusSteps.indexOf(status) > statusSteps.indexOf(s);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          side: BorderSide(color: selected ? kRed : Colors.grey.shade400, width: selected ? 2 : 1),
          backgroundColor: done ? const Color(0xFFE9F6EE) : (selected ? const Color(0xFFFDE8EA) : Colors.white),
        ),
        onPressed: busy ? null : () => _advance(s),
        child: Row(children: [
          if (done) ...[
            const Icon(Icons.check, size: 18, color: Colors.green),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label,
                    style: TextStyle(
                      color: selected ? kRed : kNavy,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    )),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(fontSize: 11, color: kMute),
                  ),
                ],
              ],
            ),
          ),
        ]),
      ),
    );
  }

  @override
  void dispose() {
    ResponderLocationTracker.instance.removeListener(_onResponderFix);
    _status.dispose();
    _hospital.dispose();
    _mapCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i = _incident;
    final pos = LatLng(i.latitude, i.longitude);
    final hospital = _hospital.value;
    final full = _fullStatuses.contains(status) || _hasFullData(i);

    return Scaffold(
      appBar: AppBar(title: Text('Road accident ${i.referenceNo}')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        SizedBox(
          height: 200,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: FlutterMap(
              mapController: _mapCtrl,
              options: MapOptions(
                initialCenter: pos,
                initialZoom: 15,
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                ),
                onMapReady: () => _mapReady = true,
              ),
              children: [
                // Free OpenStreetMap tiles: no key and no quota account needed.
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.cdrrmo_app',
                ),
                MarkerLayer(markers: [
                  Marker(
                    point: pos,
                    width: 44,
                    height: 44,
                    // Pin tip on the exact incident coordinates.
                    alignment: Alignment.topCenter,
                    child: Icon(Icons.location_pin, size: 44, color: kRed),
                  ),
                ]),
                ExpandableAttributionLayer(
                  expandedBuilder: (context) => const Text(
                    '© OpenStreetMap contributors',
                    style: TextStyle(fontSize: 11, color: Colors.black87),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_trackingStatuses.contains(status))
          ListenableBuilder(
            listenable: ResponderLocationTracker.instance,
            builder: (context, _) {
              final fix = ResponderLocationTracker.instance.lastPosition;
              if (fix == null) return const SizedBox.shrink();
              final straight = const Distance()
                  .as(LengthUnit.Meter, LatLng(fix.latitude, fix.longitude), pos)
                  .toDouble();
              final reading = DistanceDisplay.resolve(
                straightMeters: straight,
                routeMeters: _routeMeters,
                routeSeconds: _routeSeconds,
                speed: fix.speed >= 0 ? fix.speed : null,
                locationAccuracy: i.locationAccuracy,
              );
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(children: [
                  const Icon(Icons.straighten, size: 18, color: kMute),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      reading == null
                          ? 'Distance to incident: locating...'
                          : 'Distance to incident: ${reading.distanceLabel}'
                              '${reading.etaLabel == null ? '' : ' · about ${reading.etaLabel}'}',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: kNavy,
                      ),
                    ),
                  ),
                ]),
              );
            },
          ),
        ListenableBuilder(
          listenable: ResponderLocationTracker.instance,
          builder: (context, _) {
            final tracker = ResponderLocationTracker.instance;
            if (!_trackingStatuses.contains(status)) return const SizedBox.shrink();
            if (tracker.active && tracker.incidentId == i.id) {
              return Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE9F6EE),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(children: [
                      Icon(Icons.location_on, size: 15, color: Colors.green.shade800),
                      const SizedBox(width: 5),
                      Text('Sharing live location',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.green.shade900)),
                    ]),
                  ),
                ]),
              );
            }
            return Padding(
              padding: const EdgeInsets.only(top: 10),
              child: OutlinedButton.icon(
                onPressed: () => _startTracking(),
                icon: const Icon(Icons.share_location),
                label: const Text('Start sharing live location'),
              ),
            );
          },
        ),
        if (_loadingDetails)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        if (_detailsError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              const Icon(Icons.error_outline, size: 18, color: kRed),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _detailsError!,
                  style: const TextStyle(fontSize: 12, color: kRed),
                ),
              ),
              TextButton(
                onPressed: _loadFullDetails,
                child: const Text('Retry'),
              ),
            ]),
          ),
        const SizedBox(height: 8),
        if (full && _loadingDetails && !_hasFullData(i))
          _loadingCard()
        else if (!full)
          _limitedCard(i)
        else
          _fullReport(i, hospital),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: openNavigation,
          icon: const Icon(Icons.navigation),
          label: const Text('Navigate in app'),
        ),
        if (_canEditCase) ...[
          const SectionTitle('Receiving hospital'),
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(children: [
                const Icon(Icons.local_hospital_outlined, size: 20, color: kMute),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _hospitalLabel ?? 'Not set',
                        style: TextStyle(
                          color: _hospitalLabel == null ? kMute : kNavy,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if ((_incident.hospitalAddress ?? '').trim().isNotEmpty)
                        Text(
                          _incident.hospitalAddress!.trim(),
                          style: const TextStyle(fontSize: 12, color: kMute),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: _hospitalSaving || busy ? null : _setHospital,
                  child: Text(_hospitalLabel == null ? 'Set hospital' : 'Change'),
                ),
              ]),
            ),
          ),
        ],
        const SectionTitle('Update status'),
        step('en_route', 'En route'),
        step('on_scene', 'On scene'),
        step('resolved', 'Complete case',
            subtitle: 'Select the hospital, then fill the PCR'),
        const SizedBox(height: 6),
        FilledButton.icon(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => PcrScreen(incident: i)),
          ),
          icon: const Icon(Icons.assignment),
          label: const Text('Fill patient care report (PCR)'),
        ),
      ]),
    );
  }
}

class _EmptyReportItem extends StatelessWidget {
  final IconData icon;
  final String text;
  const _EmptyReportItem({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: const Color(0xFFF4F6FA),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(children: [
          Icon(icon, color: kMute),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text, style: const TextStyle(color: kMute)),
          ),
        ]),
      );
}

class _IncidentPhoto extends StatelessWidget {
  final String url;
  final Map<String, String> headers;
  final VoidCallback onTap;
  const _IncidentPhoto({
    required this.url,
    required this.headers,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: AspectRatio(
          aspectRatio: 16 / 10,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Stack(fit: StackFit.expand, children: [
              _PhotoImage(url: url, headers: headers, fit: BoxFit.cover),
              Positioned(
                right: 8,
                bottom: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.zoom_in, size: 14, color: Colors.white),
                    SizedBox(width: 4),
                    Text('Tap to zoom', style: TextStyle(fontSize: 10, color: Colors.white)),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      );
}

class _PhotoImage extends StatefulWidget {
  final String url;
  final Map<String, String> headers;
  final BoxFit fit;
  const _PhotoImage({
    required this.url,
    required this.headers,
    required this.fit,
  });

  @override
  State<_PhotoImage> createState() => _PhotoImageState();
}

class _PhotoImageState extends State<_PhotoImage> {
  int _attempt = 0;

  Future<void> _retry() async {
    await NetworkImage(widget.url, headers: widget.headers).evict();
    if (mounted) setState(() => _attempt++);
  }

  @override
  Widget build(BuildContext context) => Image.network(
        widget.url,
        key: ValueKey(_attempt),
        headers: widget.headers,
        fit: widget.fit,
        width: double.infinity,
        height: double.infinity,
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return Container(
            color: const Color(0xFFF4F6FA),
            alignment: Alignment.center,
            child: const CircularProgressIndicator(color: kRed),
          );
        },
        errorBuilder: (context, error, stackTrace) => Container(
          color: const Color(0xFFF4F6FA),
          alignment: Alignment.center,
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.broken_image_outlined, size: 34, color: kMute),
            const SizedBox(height: 6),
            const Text(
              'Could not load the photo.',
              style: TextStyle(fontSize: 12, color: kMute),
            ),
            TextButton.icon(
              onPressed: _retry,
              icon: const Icon(Icons.refresh, size: 16),
              label: const Text('Retry'),
            ),
          ]),
        ),
      );
}

class _PhotoViewer extends StatelessWidget {
  final String url;
  final Map<String, String> headers;
  const _PhotoViewer({required this.url, required this.headers});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: const Text('Incident photo'),
        ),
        body: Column(children: [
          Expanded(
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: Center(
                child: _PhotoImage(
                  url: url,
                  headers: headers,
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.only(bottom: 16),
            child: Text(
              'Pinch to zoom',
              style: TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ),
        ]),
      );
}

class _IncidentVoice extends StatefulWidget {
  final String url;
  const _IncidentVoice({super.key, required this.url});

  @override
  State<_IncidentVoice> createState() => _IncidentVoiceState();
}

class _IncidentVoiceState extends State<_IncidentVoice> {
  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<void>? _completeSub;
  StreamSubscription<PlayerState>? _stateSub;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _loading = true;
  bool _playing = false;
  bool _seeking = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    await _cancelSubscriptions();
    try {
      await _player.stop();
    } catch (_) {
      // No source is loaded yet on the first attempt.
    }
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
      _position = Duration.zero;
      _duration = Duration.zero;
      _playing = false;
    });

    try {
      final media = await Api.instance.fetchMedia(widget.url);
      if (!mounted) return;
      await _player.setSourceBytes(media.bytes, mimeType: media.mimeType);
      if (!mounted) return;

      _positionSub = _player.onPositionChanged.listen((position) {
        if (mounted && !_seeking) setState(() => _position = position);
      });
      _durationSub = _player.onDurationChanged.listen((duration) {
        if (mounted) setState(() => _duration = duration);
      });
      _completeSub = _player.onPlayerComplete.listen((_) {
        if (mounted) {
          setState(() {
            _playing = false;
            _position = Duration.zero;
          });
        }
      });
      _stateSub = _player.onPlayerStateChanged.listen((state) {
        if (mounted) setState(() => _playing = state == PlayerState.playing);
      });

      final duration = await _player.getDuration();
      if (!mounted) return;
      setState(() {
        _duration = duration ?? _duration;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = errorText(e);
        });
      }
    }
  }

  Future<void> _cancelSubscriptions() async {
    await _positionSub?.cancel();
    await _durationSub?.cancel();
    await _completeSub?.cancel();
    await _stateSub?.cancel();
    _positionSub = null;
    _durationSub = null;
    _completeSub = null;
    _stateSub = null;
  }

  Future<void> _toggle() async {
    if (_loading || _error != null) return;
    if (_playing) {
      await _player.pause();
      return;
    }
    if (_duration > Duration.zero && _position >= _duration) {
      await _player.seek(Duration.zero);
    }
    await _player.resume();
  }

  String _fmt(Duration value) {
    final minutes = value.inMinutes;
    final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _durationSub?.cancel();
    _completeSub?.cancel();
    _stateSub?.cancel();
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: kRed),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text('Loading voice note...', style: TextStyle(color: kNavy)),
            ),
          ]),
        ),
      );
    }

    if (_error != null) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.mic_off_outlined, color: kRed),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Could not load the voice note.',
                  style: TextStyle(fontWeight: FontWeight.w600, color: kNavy),
                ),
              ),
            ]),
            const SizedBox(height: 4),
            Text(_error!, style: const TextStyle(fontSize: 12, color: kMute)),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Retry'),
              ),
            ),
          ]),
        ),
      );
    }

    final max = _duration.inMilliseconds <= 0 ? 1.0 : _duration.inMilliseconds.toDouble();
    final value = _position.inMilliseconds
        .clamp(0, _duration.inMilliseconds <= 0 ? 1 : _duration.inMilliseconds)
        .toDouble();

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 14, 6),
        child: Row(children: [
          IconButton(
            iconSize: 40,
            color: kRed,
            tooltip: _playing ? 'Pause' : 'Play',
            onPressed: _toggle,
            icon: Icon(_playing ? Icons.pause_circle_filled : Icons.play_circle_filled),
          ),
          Expanded(
            child: Column(children: [
              Slider(
                value: value,
                max: max,
                activeColor: kRed,
                onChangeStart: _duration > Duration.zero
                    ? (_) => setState(() => _seeking = true)
                    : null,
                onChanged: _duration > Duration.zero
                    ? (v) => setState(() => _position = Duration(milliseconds: v.round()))
                    : null,
                onChangeEnd: _duration > Duration.zero
                    ? (v) async {
                        await _player.seek(Duration(milliseconds: v.round()));
                        if (mounted) setState(() => _seeking = false);
                      }
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_fmt(_position), style: const TextStyle(fontSize: 11, color: kMute)),
                    Text(_fmt(_duration), style: const TextStyle(fontSize: 11, color: kMute)),
                  ],
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}


/// Result of the optional hospital picker: an [id] when one was chosen, no id
/// when the responder completes without a hospital.
class _HospitalChoice {
  final int? id;
  final String? name;
  const _HospitalChoice({this.id, this.name});
}

/// Stepper dialog for the casualty count (0-99). Returns the chosen number, or
/// null when it is dismissed.
class _CasualtiesDialog extends StatefulWidget {
  final int? initial;
  const _CasualtiesDialog({this.initial});

  @override
  State<_CasualtiesDialog> createState() => _CasualtiesDialogState();
}

class _CasualtiesDialogState extends State<_CasualtiesDialog> {
  late int _value = (widget.initial ?? 1).clamp(0, 99);

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('People hurt'),
        content: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            tooltip: 'One fewer',
            onPressed: _value <= 0 ? null : () => setState(() => _value--),
            icon: const Icon(Icons.remove_circle_outline),
          ),
          SizedBox(
            width: 48,
            child: Text(
              '$_value',
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 22, fontWeight: FontWeight.w800, color: kNavy),
            ),
          ),
          IconButton(
            tooltip: 'One more',
            onPressed: _value >= 99 ? null : () => setState(() => _value++),
            icon: const Icon(Icons.add_circle_outline),
          ),
        ]),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, _value),
            child: const Text('Save'),
          ),
        ],
      );
}

class _HospitalPickerSheet extends StatefulWidget {
  final double lat;
  final double lng;

  /// The hospital already set for the case, highlighted when the list loads.
  final int? initialId;

  /// True while completing the case (offers "complete without a hospital"),
  /// false when the responder is only setting the receiving hospital.
  final bool forCompletion;
  final void Function(Map<String, Object>?) onSelected;
  const _HospitalPickerSheet({
    required this.lat,
    required this.lng,
    required this.onSelected,
    this.initialId,
    this.forCompletion = true,
  });

  @override
  State<_HospitalPickerSheet> createState() => _HospitalPickerSheetState();
}

class _HospitalPickerSheetState extends State<_HospitalPickerSheet> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _hospitals = [];
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await Api.instance.getNearestHospitals(widget.lat, widget.lng);
      if (!mounted) return;
      final initialId = widget.initialId;
      var index = 0;
      if (initialId != null) {
        final found = list.indexWhere((h) {
          final id = h['id'];
          return (id is int ? id : int.tryParse(id?.toString() ?? '')) ==
              initialId;
        });
        if (found >= 0) index = found;
      }
      setState(() {
        _hospitals = list;
        _selectedIndex = index;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorText(e);
        _loading = false;
      });
    }
  }

  String _distance(Map<String, dynamic> h) {
    final d = h['distance_km'];
    if (d == null) return '';
    final v = d is num ? d.toDouble() : double.tryParse(d.toString());
    if (v == null) return '';
    return '${v.toStringAsFixed(1)} km';
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.forCompletion
                  ? 'Select the receiving hospital'
                  : 'Set the receiving hospital',
              style: const TextStyle(
                  fontWeight: FontWeight.w700, color: kNavy, fontSize: 16),
            ),
            const SizedBox(height: 4),
            Text(
              widget.forCompletion
                  ? 'Optional: complete without one when no transport is needed.'
                  : 'Shown to the citizen as the destination.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: kMute),
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(color: kRed),
              )
            else if (_error != null)
              Column(children: [
                Text(_error!, style: const TextStyle(color: kRed)),
                const SizedBox(height: 8),
                FilledButton(onPressed: _load, child: const Text('Retry')),
              ])
            else if (_hospitals.isEmpty)
              Column(children: [
                const Text('No hospitals found nearby.', style: TextStyle(color: kMute)),
                const SizedBox(height: 8),
                FilledButton(onPressed: _load, child: const Text('Retry')),
              ])
            else ...[
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _hospitals.length,
                  itemBuilder: (ctx, i) {
                    final h = _hospitals[i];
                    final selected = i == _selectedIndex;
                    return ListTile(
                      leading: Icon(Icons.local_hospital_outlined,
                          color: selected ? kRed : kMute),
                      title: Text(h['name']?.toString() ?? ''),
                      subtitle: Text(_distance(h)),
                      trailing: i == 0
                          ? Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE9F6EE),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Text(
                                'Nearest',
                                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.green),
                              ),
                            )
                          : null,
                      selected: selected,
                      onTap: () => setState(() => _selectedIndex = i),
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () {
                  final h = _hospitals[_selectedIndex];
                  widget.onSelected(Map<String, Object>.from(h));
                  final id = h['id'];
                  Navigator.pop(
                    context,
                    _HospitalChoice(
                      id: id is int ? id : int.tryParse(id.toString()),
                      name: h['name']?.toString(),
                    ),
                  );
                },
                child: const Text('Confirm'),
              ),
            ],
            const SizedBox(height: 4),
            if (widget.forCompletion)
              TextButton(
                onPressed: () => Navigator.pop(context, const _HospitalChoice()),
                child: const Text('Complete without a hospital'),
              ),
          ],
        ),
      ),
    );
  }
}


class _ScenePhotoViewer extends StatelessWidget {
  final String url;
  final Map<String, String> headers;
  final String? caption;
  final bool canDelete;
  final VoidCallback? onDelete;
  const _ScenePhotoViewer({
    required this.url,
    required this.headers,
    this.caption,
    this.canDelete = false,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: const Text('Scene photo'),
          actions: [
            if (canDelete && onDelete != null)
              IconButton(
                tooltip: 'Delete',
                icon: const Icon(Icons.delete_outline),
                onPressed: () {
                  Navigator.pop(context);
                  onDelete!();
                },
              ),
          ],
        ),
        body: Column(children: [
          Expanded(
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 5,
              child: Center(
                child: _PhotoImage(
                  url: url,
                  headers: headers,
                  fit: BoxFit.contain,
                ),
              ),
            ),
          ),
          if (caption != null && caption!.trim().isNotEmpty)
            Container(
              width: double.infinity,
              color: Colors.black87,
              padding: const EdgeInsets.all(12),
              child: Text(
                caption!,
                style: const TextStyle(color: Colors.white),
              ),
            ),
        ]),
      );
}

class _PhotoUploadDialog extends StatefulWidget {
  final int incidentId;
  final XFile file;
  const _PhotoUploadDialog({
    required this.incidentId,
    required this.file,
  });

  @override
  State<_PhotoUploadDialog> createState() => _PhotoUploadDialogState();
}

class _PhotoUploadDialogState extends State<_PhotoUploadDialog> {
  final _captionCtrl = TextEditingController();
  bool _uploading = false;
  String? _error;

  @override
  void dispose() {
    _captionCtrl.dispose();
    super.dispose();
  }

  Future<void> _upload() async {
    setState(() {
      _uploading = true;
      _error = null;
    });
    try {
      final pos = ResponderLocationTracker.instance.lastPosition;
      final key = DateTime.now().microsecondsSinceEpoch.toString();
      await Api.instance.uploadIncidentPhoto(
        widget.incidentId,
        filePath: widget.file.path,
        caption: _captionCtrl.text,
        takenAt: DateTime.now(),
        latitude: pos?.latitude,
        longitude: pos?.longitude,
        idempotencyKey: key,
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = errorText(e);
        _uploading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Add scene photo'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.file(
                  File(widget.file.path),
                  height: 200,
                  width: double.infinity,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => Container(
                    height: 200,
                    color: const Color(0xFFF4F6FA),
                    alignment: Alignment.center,
                    child: const Icon(Icons.broken_image_outlined),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _captionCtrl,
                enabled: !_uploading,
                decoration: const InputDecoration(
                  labelText: 'Caption (optional)',
                ),
              ),
              if (_uploading) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(minHeight: 2),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(fontSize: 12, color: kRed)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _uploading ? null : () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _uploading ? null : _upload,
            child: Text(_error != null ? 'Retry' : 'Upload'),
          ),
        ],
      );
}
