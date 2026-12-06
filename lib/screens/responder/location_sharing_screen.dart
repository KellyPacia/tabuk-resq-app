import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../../widgets/common.dart';

/// Explains live location sharing and asks for "While using the app" first,
/// then "Allow all the time" so sharing continues with the screen off.
Future<bool> requestLocationSharing(BuildContext context, {String? referenceNo}) async {
  final result = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => LocationSharingScreen(referenceNo: referenceNo),
    ),
  );
  return result == true;
}

class LocationSharingScreen extends StatefulWidget {
  final String? referenceNo;

  const LocationSharingScreen({super.key, this.referenceNo});

  @override
  State<LocationSharingScreen> createState() => _LocationSharingScreenState();
}

class _LocationSharingScreenState extends State<LocationSharingScreen> {
  bool busy = false;
  LocationPermission? permission;

  @override
  void initState() {
    super.initState();
    _readPermission();
  }

  Future<void> _readPermission() async {
    try {
      final p = await Geolocator.checkPermission();
      if (mounted) setState(() => permission = p);
    } catch (_) {
      // The plugin is unavailable in a non-device environment.
    }
  }

  Future<void> _ask() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        await Geolocator.openLocationSettings();
        if (mounted) {
          showMsg(context, 'Turn on location (GPS), then tap Allow location again.');
        }
        return;
      }

      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await Geolocator.requestPermission();
      }
      if (p == LocationPermission.deniedForever) {
        if (mounted) {
          await _openSettingsDialog(
            'Location is blocked',
            'Allow location for TABUK RESQ in Settings, then return here.',
          );
        }
        return;
      }
      if (p == LocationPermission.denied) {
        if (mounted) {
          showMsg(context, 'Location permission is needed to share your live position.');
        }
        return;
      }

      if (p == LocationPermission.whileInUse) {
        // A second request asks Android for "Allow all the time". On Android 11+
        // the system sends the responder to Settings instead.
        p = await Geolocator.requestPermission();
      }

      if (p == LocationPermission.whileInUse) {
        if (!mounted) return;
        await _explainBackgroundAccess();
        return;
      }

      if (!mounted) return;
      if (p == LocationPermission.always) {
        Navigator.pop(context, true);
      } else {
        showMsg(context, 'Location permission is needed to share your live position.');
      }
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    } finally {
      if (mounted) {
        setState(() => busy = false);
        await _readPermission();
      }
    }
  }

  Future<void> _explainBackgroundAccess() async {
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Allow all the time'),
        content: const Text(
          'To keep sharing your position while the screen is off, set Location permission '
          'to "Allow all the time". Open Settings, choose Permissions > Location, then '
          'Allow all the time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Later'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Open settings'),
          ),
        ],
      ),
    );
    if (open == true) await Geolocator.openAppSettings();
    if (mounted) Navigator.pop(context, true);
  }

  Future<void> _openSettingsDialog(String title, String body) async {
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Open settings'),
          ),
        ],
      ),
    );
    if (open == true) await Geolocator.openAppSettings();
  }

  String get _permissionText => switch (permission) {
        LocationPermission.always => 'Allowed all the time',
        LocationPermission.whileInUse => 'Allowed while using the app',
        LocationPermission.deniedForever => 'Blocked in Settings',
        LocationPermission.denied => 'Not allowed yet',
        LocationPermission.unableToDetermine => 'Not available',
        null => 'Checking...',
      };

  bool get _granted =>
      permission == LocationPermission.always || permission == LocationPermission.whileInUse;

  @override
  Widget build(BuildContext context) {
    final reference = widget.referenceNo;
    return Scaffold(
      appBar: AppBar(title: const Text('Share live location')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        const Icon(Icons.share_location, size: 64, color: kRed),
        const SizedBox(height: 12),
        const Text(
          'Citizens can follow your response',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: kNavy),
        ),
        const SizedBox(height: 6),
        Text(
          reference == null
              ? 'Your live position helps the citizen see that help is on the way.'
              : 'For report $reference, your live position helps the citizen see that help is on the way.',
          style: const TextStyle(color: kMute),
        ),
        const SizedBox(height: 18),
        _point(Icons.navigation, 'Your position is sent every 5 seconds while the incident is active.'),
        _point(Icons.map, 'The citizen sees your moving marker, the route and your ETA.'),
        _point(Icons.notifications_active,
            'A persistent notification "Sharing location for incident" stays visible.'),
        _point(Icons.stop_circle, 'Sharing stops when the incident is resolved or cancelled.'),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFFF2F5FB),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(
                _granted ? Icons.check_circle : Icons.info_outline,
                size: 18,
                color: _granted ? Colors.green.shade700 : kMute,
              ),
              const SizedBox(width: 8),
              Text(
                'Location: $_permissionText',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: kNavy),
              ),
            ]),
            const SizedBox(height: 8),
            const Text(
              'Android asks for "While using the app" first, then "Allow all the time" '
              'so sharing can continue with the screen off.',
              style: TextStyle(fontSize: 12, color: kMute),
            ),
          ]),
        ),
        const SizedBox(height: 22),
        FilledButton.icon(
          onPressed: busy ? null : _ask,
          icon: const Icon(Icons.my_location),
          label: Text(busy ? 'Asking...' : _granted ? 'Continue' : 'Allow location'),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context, false),
          child: const Text('Not now'),
        ),
      ]),
    );
  }

  Widget _point(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: const BoxDecoration(
              color: Color(0xFFFDE8EA),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 18, color: kRed),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(text, style: const TextStyle(color: kNavy, height: 1.35)),
            ),
          ),
        ]),
      );
}
