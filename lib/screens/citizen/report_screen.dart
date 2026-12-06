import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../models.dart';
import '../../services/api.dart';
import '../../services/location.dart';
import '../../state.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

class ReportScreen extends StatefulWidget {
  final VoidCallback onSent;
  const ReportScreen({super.key, required this.onSent});
  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  final speech = SpeechToText();
  final recorder = AudioRecorder();
  final player = AudioPlayer();
  final story = TextEditingController();
  String severity = 'serious';
  String type = 'other';
  double? lat, lng;
  double? accuracy;
  final MapController _mapCtrl = MapController();
  bool _mapReady = false;
  double _zoom = 15;
  String _idempotencyKey = '';
  bool _slow = false;
  Timer? _slowTimer;
  bool locating = false;
  String? locationStatus;
  bool manualPin = false;
  String? photoPath;
  String? voicePath;
  bool listening = false;
  bool recording = false;
  int recordSeconds = 0;
  Timer? recordTimer;
  bool playingVoice = false;
  bool busy = false;
  // People hurt, defaulting to 1; null means the reporter is not sure yet.
  int? casualties = 1;

  @override
  void initState() {
    super.initState();
    _idempotencyKey = _newIdempotencyKey();
    player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => playingVoice = false);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => useGps());
  }

  Future<void> useGps() async {
    if (locating) return;
    setState(() {
      locating = true;
      locationStatus = 'Getting your exact location...';
    });
    try {
      final p = await getPosition(
        maxWait: const Duration(seconds: 25),
        onProgress: (acc) {
          if (!mounted) return;
          setState(() {
            locationStatus = 'Getting your exact location...\nAccuracy: ${acc.toStringAsFixed(0)} m';
          });
        },
      );
      if (!mounted) return;
      setState(() {
        lat = p.latitude;
        lng = p.longitude;
        accuracy = p.accuracy;
        manualPin = false;
        locating = false;
        locationStatus =
            'Using your current location (accuracy ${p.accuracy.toStringAsFixed(0)} m)';
      });
      _centerOnPin();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        locating = false;
        locationStatus = errorText(e);
      });
    }
  }

  /// Free OpenStreetMap tiles: no key and no quota account needed.
  static Widget get _tileLayer => TileLayer(
        urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        userAgentPackageName: 'com.example.cdrrmo_app',
      );

  /// Brings the map to the pin after a GPS fix, keeping the current zoom.
  void _centerOnPin() {
    if (!_mapReady || lat == null || lng == null) return;
    _mapCtrl.move(LatLng(lat!, lng!), _zoom < 15 ? 15 : _zoom);
  }

  /// Drags the report pin on screen and converts the movement back to GPS.
  void _dragPin(DragUpdateDetails details) {
    if (!_mapReady || lat == null || lng == null) return;
    final camera = _mapCtrl.camera;
    final screen = camera.latLngToScreenOffset(LatLng(lat!, lng!)) + details.delta;
    final point = camera.screenOffsetToLatLng(screen);
    setState(() {
      lat = point.latitude;
      lng = point.longitude;
      accuracy = null;
      manualPin = true;
      locationStatus = 'Location set manually (drag the pin)';
    });
  }

  Future<void> toggleMic() async {
    if (listening) {
      await speech.stop();
      setState(() => listening = false);
      return;
    }
    final ok = await speech.initialize(onError: (_) => setState(() => listening = false));
    if (!ok) {
      if (mounted) showMsg(context, 'Speech is not available. You can type instead.');
      return;
    }
    setState(() => listening = true);
    await speech.listen(
      onResult: (r) => setState(() => story.text = r.recognizedWords),
      listenOptions: SpeechListenOptions(partialResults: true),
    );
  }

  Future<void> pickPhoto() async {
    final f = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 70);
    if (f != null) setState(() => photoPath = f.path);
  }

  Future<void> startRecording() async {
    if (listening) {
      await speech.stop();
      setState(() => listening = false);
    }
    bool ok = false;
    try {
      ok = await recorder.hasPermission(request: true);
    } catch (e) {
      if (mounted) showMsg(context, 'Microphone permission is needed to record a voice note.');
      return;
    }
    if (!ok) {
      if (mounted) {
        showMsg(context, 'Microphone permission is needed to record a voice note. Please allow it in settings.');
      }
      return;
    }
    final path = '${Directory.systemTemp.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
    try {
      await recorder.start(const RecordConfig(encoder: AudioEncoder.aacLc), path: path);
      setState(() {
        recording = true;
        recordSeconds = 0;
        voicePath = null;
      });
      recordTimer?.cancel();
      recordTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted) return;
        setState(() => recordSeconds++);
        if (recordSeconds >= 60) {
          stopRecording();
        }
      });
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    }
  }

  Future<void> stopRecording() async {
    recordTimer?.cancel();
    recordTimer = null;
    try {
      final path = await recorder.stop();
      setState(() {
        recording = false;
        if (path != null && path.isNotEmpty) voicePath = path;
      });
    } catch (e) {
      setState(() => recording = false);
      if (mounted) showMsg(context, errorText(e));
    }
  }

  Future<void> deleteVoice() async {
    if (recording) await stopRecording();
    if (voicePath != null) {
      try {
        await File(voicePath!).delete();
      } catch (_) {}
    }
    try {
      await player.stop();
    } catch (_) {}
    setState(() {
      voicePath = null;
      recordSeconds = 0;
      playingVoice = false;
    });
  }

  Future<void> toggleVoicePlayback() async {
    if (voicePath == null) return;
    if (playingVoice) {
      await player.pause();
      setState(() => playingVoice = false);
      return;
    }
    try {
      await player.play(DeviceFileSource(voicePath!));
      setState(() => playingVoice = true);
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    }
  }

  String _fmt(int seconds) {
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  Future<void> submit() async {
    if (busy) return;
    if (lat == null || lng == null) {
      return showMsg(
          context, 'Set a location: turn on GPS or tap the map to place the pin.');
    }
    setState(() {
      busy = true;
      _slow = false;
    });
    _slowTimer?.cancel();
    _slowTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _slow = true);
    });
    try {
      final sub = await Api.instance.createIncident(
        lat: lat!, lng: lng!, accidentType: type, severity: severity,
        story: story.text.trim().isEmpty ? null : story.text.trim(),
        photoPath: photoPath,
        voicePath: voicePath,
        idempotencyKey: _idempotencyKey,
        locationAccuracy: accuracy,
        casualtiesCount: casualties,
      );
      if (!mounted) return;
      _slowTimer?.cancel();
      context.read<AuthState>().setCurrent(sub.incident, verified: true);
      if (sub.duplicate) {
        // An active report already exists: nothing was created, so keep the
        // form and the same Idempotency-Key untouched.
        setState(() {
          busy = false;
          _slow = false;
        });
        await showDuplicateIncidentDialog(
          context,
          sub,
          onTrackResponder: widget.onSent,
        );
        return;
      }
      showMsg(context, 'Report sent.');
      _clearForm();
      widget.onSent();
    } catch (e) {
      if (mounted) {
        _slowTimer?.cancel();
        showMsg(context, errorText(e));
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          _slow = false;
        });
      }
    }
  }

  void _clearForm() {
    story.clear();
    setState(() {
      lat = null;
      lng = null;
      accuracy = null;
      manualPin = false;
      locationStatus = null;
      photoPath = null;
      voicePath = null;
      recordSeconds = 0;
      playingVoice = false;
      casualties = 1;
      _idempotencyKey = _newIdempotencyKey();
    });
  }

  String _newIdempotencyKey() {
    final r = Random();
    final bytes = List<int>.generate(16, (_) => r.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final h = bytes.map(hex).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    _mapCtrl.dispose();
    speech.stop();
    recordTimer?.cancel();
    unawaited(recorder.dispose());
    unawaited(player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(20), children: [
        const Text('Report road accident', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: kNavy)),
        const SectionTitle('Where is it?'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text(
                    lat == null
                        ? 'Location not set'
                        : '${lat!.toStringAsFixed(5)}, ${lng!.toStringAsFixed(5)}',
                    style: const TextStyle(fontWeight: FontWeight.w600, color: kNavy),
                  ),
                ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(minimumSize: const Size(90, 44)),
                  onPressed: locating ? null : useGps,
                  child: Text(locating ? 'Locating...' : 'Use my location'),
                ),
              ]),
              if (locationStatus != null) ...[
                const SizedBox(height: 6),
                Row(children: [
                  if (locating)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                  Expanded(
                    child: Text(
                      locationStatus!,
                      style: TextStyle(
                        fontSize: 12,
                        color: (lat == null) ? kRed : (manualPin ? kMute : Colors.green.shade800),
                      ),
                    ),
                  ),
                ]),
              ],
              const SizedBox(height: 8),
              SizedBox(
                height: 200,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: FlutterMap(
                    mapController: _mapCtrl,
                    options: MapOptions(
                      initialCenter: (lat != null && lng != null)
                          ? LatLng(lat!, lng!)
                          : const LatLng(17.44, 121.45),
                      initialZoom: 15,
                      interactionOptions: const InteractionOptions(
                        flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                      ),
                      onMapReady: () {
                        _mapReady = true;
                        // A GPS fix may have arrived before the map finished
                        // building, so bring the pin into view.
                        _centerOnPin();
                      },
                      onPositionChanged: (camera, _) => _zoom = camera.zoom,
                      onTap: (tapPosition, point) {
                        setState(() {
                          lat = point.latitude;
                          lng = point.longitude;
                          accuracy = null;
                          manualPin = true;
                          locationStatus = 'Location set manually (tap map to move pin)';
                        });
                      },
                    ),
                    children: [
                      _tileLayer,
                      CircleLayer(circles: [
                        // GPS accuracy radius around the pin, in meters.
                        if (lat != null && lng != null && accuracy != null)
                          CircleMarker(
                            point: LatLng(lat!, lng!),
                            radius: accuracy!,
                            useRadiusInMeter: true,
                            color: Colors.blue.withValues(alpha: 0.15),
                            borderColor: Colors.blue.shade700,
                            borderStrokeWidth: 2,
                          ),
                      ]),
                      MarkerLayer(markers: [
                        if (lat != null && lng != null)
                          Marker(
                            point: LatLng(lat!, lng!),
                            width: 48,
                            height: 48,
                            // Pin tip on the coordinate; drag the pin to correct it.
                            alignment: Alignment.topCenter,
                            child: GestureDetector(
                              onPanUpdate: _dragPin,
                              child: const Icon(Icons.location_pin, size: 48, color: kRed),
                            ),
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
              const SizedBox(height: 6),
              const Text(
                'Tap the map to move the pin if GPS is unavailable. A report is never sent with made-up coordinates.',
                style: TextStyle(fontSize: 11, color: kMute),
              ),
            ]),
          ),
        ),
        const SectionTitle('What kind of accident?'),
        DropdownButtonFormField<String>(
          initialValue: type,
          items: accidentTypes.entries.map((e) => DropdownMenuItem(value: e.key, child: Text(e.value))).toList(),
          onChanged: (v) => setState(() => type = v ?? 'other'),
        ),
        const SectionTitle('What happened? Tap the mic and speak'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(children: [
              Row(children: [
                GestureDetector(
                  onTap: toggleMic,
                  child: CircleAvatar(
                    radius: 32,
                    backgroundColor: listening ? Colors.black87 : kRed,
                    child: Icon(listening ? Icons.stop : Icons.mic, color: Colors.white, size: 30),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(child: Text(listening ? 'Listening... tap to stop' : 'Tap to record speech', style: const TextStyle(color: kMute))),
              ]),
              const SizedBox(height: 12),
              TextField(
                controller: story,
                maxLines: 3,
                decoration: const InputDecoration(hintText: 'Your spoken report appears here. You can also edit it.'),
              ),
            ]),
          ),
        ),
        const SectionTitle('Voice recording (up to 60s)'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(children: [
              Row(children: [
                GestureDetector(
                  onTap: recording ? stopRecording : startRecording,
                  child: CircleAvatar(
                    radius: 32,
                    backgroundColor: recording ? Colors.black87 : kRed,
                    child: Icon(recording ? Icons.stop : Icons.fiber_manual_record, color: Colors.white, size: 30),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(child: Text(
                  recording
                      ? 'Recording... ${_fmt(recordSeconds)} (tap to stop)'
                      : voicePath == null
                          ? 'Tap to record a voice note'
                          : 'Recorded ${_fmt(recordSeconds)}',
                  style: const TextStyle(color: kMute),
                )),
              ]),
              if (voicePath != null && !recording) ...[
                const SizedBox(height: 12),
                Row(children: [
                  IconButton(
                    onPressed: toggleVoicePlayback,
                    icon: Icon(playingVoice ? Icons.pause_circle_filled : Icons.play_circle_filled),
                    color: kRed,
                    iconSize: 40,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(playingVoice ? 'Playing...' : 'Play back', style: const TextStyle(color: kMute))),
                  IconButton(
                    onPressed: deleteVoice,
                    icon: const Icon(Icons.delete_outline),
                    color: kRed,
                  ),
                ]),
              ],
            ]),
          ),
        ),
        const SectionTitle('Severity'),
        SegmentedButton<String>(
          segments: severities.entries.map((e) => ButtonSegment(value: e.key, label: Text(e.value, style: const TextStyle(fontSize: 12)))).toList(),
          selected: {severity},
          onSelectionChanged: (s) => setState(() => severity = s.first),
        ),
        const SizedBox(height: 14),
        const SectionTitle('How many people are hurt? (optional)'),
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(children: [
              const Expanded(
                child: Padding(
                  padding: EdgeInsets.only(left: 6),
                  child: Text(
                    'Number of people hurt',
                    style: TextStyle(fontWeight: FontWeight.w600, color: kNavy),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'One fewer',
                onPressed: (casualties == null || casualties! <= 0)
                    ? null
                    : () => setState(() => casualties = casualties! - 1),
                icon: const Icon(Icons.remove_circle_outline),
              ),
              SizedBox(
                width: 72,
                child: Text(
                  casualties?.toString() ?? 'Not sure',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w800, color: kNavy),
                ),
              ),
              IconButton(
                tooltip: 'One more',
                onPressed: (casualties != null && casualties! >= 99)
                    ? null
                    : () => setState(() => casualties = (casualties ?? 0) + 1),
                icon: const Icon(Icons.add_circle_outline),
              ),
            ]),
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => setState(
                () => casualties = casualties == null ? 1 : null),
            child: Text(casualties == null ? 'Set a number' : 'Not sure'),
          ),
        ),
        OutlinedButton.icon(
          onPressed: pickPhoto,
          icon: const Icon(Icons.photo_camera),
          label: Text(photoPath == null ? 'Add photo' : 'Photo added (tap to retake)'),
        ),
        if (photoPath != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.file(File(photoPath!), height: 140, fit: BoxFit.cover)),
          ),
        const SizedBox(height: 18),
        FilledButton(
          onPressed: busy ? null : submit,
          child: busy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    ),
                    const SizedBox(width: 8),
                    Text(_slow ? 'Still sending, please wait' : 'Sending...'),
                  ],
                )
              : const Text('Submit report'),
        ),
      ]);
}
