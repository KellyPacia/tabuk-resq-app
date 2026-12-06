import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vibration/vibration.dart';

import '../../models.dart';
import '../../services/api.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

enum AlertResult { accepted, declined, taken }

/// Full-screen incoming alert: looping alarm, vibration, Accept / Decline.
class LiveAlert extends StatefulWidget {
  final Incident incident;
  final Future<double?> distanceKm;
  const LiveAlert({super.key, required this.incident, required this.distanceKm});

  @override
  State<LiveAlert> createState() => _LiveAlertState();
}

class _LiveAlertState extends State<LiveAlert> {
  final AudioPlayer _player = AudioPlayer();
  Timer? _vibe;
  Timer? _clock;
  int seconds = 60;
  double? km;
  bool busy = false;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _startAlarm();
    widget.distanceKm.then((d) {
      if (mounted) setState(() => km = d);
    }, onError: (_) {});
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || busy) return;
      if (seconds <= 1) {
        _finish(AlertResult.declined);
      } else {
        setState(() => seconds--);
      }
    });
  }

  Future<void> _startAlarm() async {
    try {
      await _player.setReleaseMode(ReleaseMode.loop);
      await _player.play(AssetSource('audio/alarm.wav'));
    } catch (_) {
      // Sound is best effort; the screen and vibration still alert.
    }
    try {
      if (await Vibration.hasVibrator() == true) {
        Vibration.vibrate(duration: 500);
        _vibe = Timer.periodic(
          const Duration(milliseconds: 900),
          (_) => Vibration.vibrate(duration: 500),
        );
      }
    } catch (_) {}
  }

  Future<void> _stopAlarm() async {
    _vibe?.cancel();
    _vibe = null;
    try {
      await _player.stop();
    } catch (_) {}
    try {
      await Vibration.cancel();
    } catch (_) {}
  }

  Future<void> _finish(AlertResult result) async {
    if (_finished) return;
    _finished = true;
    await _stopAlarm();
    if (mounted) Navigator.of(context).pop(result);
  }

  Future<void> _accept() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await Api.instance.acceptIncident(widget.incident.id);
      await _finish(AlertResult.accepted);
    } on ApiException catch (e) {
      if (e.statusCode == 409) {
        await _finish(AlertResult.taken);
        return;
      }
      if (mounted) {
        setState(() => busy = false);
        showMsg(context, errorText(e));
      }
    } catch (e) {
      if (mounted) {
        setState(() => busy = false);
        showMsg(context, errorText(e));
      }
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    _vibe?.cancel();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final i = widget.incident;
    final place = i.sceneLocation ?? '${i.latitude.toStringAsFixed(5)}, ${i.longitude.toStringAsFixed(5)}';
    final severity = i.severity;
    return Scaffold(
      backgroundColor: kRed,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 34),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    i.isSos ? 'SOS EMERGENCY' : 'NEW EMERGENCY',
                    style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: 1),
                  ),
                ),
                Text('${seconds}s',
                    style: const TextStyle(color: Colors.white70, fontSize: 18, fontWeight: FontWeight.w700)),
              ]),
              const SizedBox(height: 8),
              const Text('A road accident needs a responder.',
                  style: TextStyle(color: Colors.white70)),
              const SizedBox(height: 16),
              Expanded(
                child: SingleChildScrollView(
                  child: Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(accidentTypes[i.accidentType] ?? 'Road accident',
                          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: kNavy)),
                      const SizedBox(height: 12),
                      _line(Icons.place_outlined, place),
                      _line(Icons.warning_outlined,
                          severity == null ? 'Severity: not set' : 'Severity: ${severities[severity] ?? severity}'),
                      _line(Icons.straighten, km == null ? 'Distance: locating...' : 'Distance: ${km!.toStringAsFixed(1)} km'),
                      _line(Icons.confirmation_number_outlined, 'Report ${i.referenceNo}'),
                      const SizedBox(height: 6),
                      Text('Reported ${_ago(i.createdAt)}',
                          style: const TextStyle(color: kMute, fontSize: 13)),
                    ]),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: kRed,
                  minimumSize: const Size.fromHeight(62),
                ),
                onPressed: busy ? null : _accept,
                child: Text(busy ? 'Accepting...' : 'ACCEPT', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white, width: 2),
                  minimumSize: const Size.fromHeight(56),
                ),
                onPressed: busy ? null : () => _finish(AlertResult.declined),
                child: const Text('DECLINE', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _line(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 19, color: kMute),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(color: kNavy, fontSize: 15))),
        ]),
      );

  String _ago(DateTime when) {
    final mins = DateTime.now().difference(when).inMinutes;
    if (mins < 1) return 'just now';
    if (mins == 1) return '1 min ago';
    return '$mins min ago';
  }
}
