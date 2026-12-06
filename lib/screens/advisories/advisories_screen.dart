import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models.dart';
import '../../services/api.dart';
import '../../services/push_notifications.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

class AdvisoriesScreen extends StatefulWidget {
  final bool active;
  const AdvisoriesScreen({super.key, this.active = true});

  @override
  State<AdvisoriesScreen> createState() => _AdvisoriesScreenState();
}

class _AdvisoriesScreenState extends State<AdvisoriesScreen> {
  List<Advisory> _items = const [];
  bool _loading = true;
  String? _error;
  StreamSubscription<void>? _pushSub;

  @override
  void initState() {
    super.initState();
    _load();
    _pushSub = PushNotifications.instance.advisoryArrivals.listen((_) {
      if (mounted) _load();
    });
  }

  @override
  void didUpdateWidget(covariant AdvisoriesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      _load();
    }
  }

  @override
  void dispose() {
    _pushSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await Api.instance.getAdvisories();
      if (!mounted) return;
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = errorText(e);
      });
    }
  }

  Color _severityColor(String severity) {
    switch (severity) {
      case 'critical':
        return Colors.red.shade700;
      case 'warning':
        return Colors.amber.shade700;
      default:
        return Colors.blue.shade700;
    }
  }

  String _area(Advisory a) => a.areaName ?? 'All areas';

  String _time(Advisory a) {
    final t = (a.publishedAt ?? DateTime.now()).toLocal();
    final now = DateTime.now();
    final diff = now.difference(t);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} h ago';
    return '${t.month}/${t.day}/${t.year}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Advisories')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _loading && _items.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : _error != null && _items.isEmpty
                ? ListView(children: [
                    const SizedBox(height: 80),
                    Center(child: Text(_error!, style: const TextStyle(color: kRed))),
                    const SizedBox(height: 12),
                    Center(
                      child: FilledButton.icon(
                        onPressed: _load,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry'),
                      ),
                    ),
                  ])
                : _items.isEmpty
                    ? ListView(children: const [
                        SizedBox(height: 120),
                        Center(child: Text('No active advisories', style: TextStyle(color: kMute))),
                      ])
                    : ListView.builder(
                        padding: const EdgeInsets.all(12),
                        itemCount: _items.length,
                        itemBuilder: (_, i) {
                          final a = _items[i];
                          final color = _severityColor(a.severity);
                          return Card(
                            margin: const EdgeInsets.only(bottom: 10),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => AdvisoryDetailScreen(advisory: a),
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: color.withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(20),
                                          border: Border.all(color: color),
                                        ),
                                        child: Text(
                                          a.severity.toUpperCase(),
                                          style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: color),
                                        ),
                                      ),
                                      const Spacer(),
                                      Text(_time(a), style: const TextStyle(fontSize: 11, color: kMute)),
                                    ]),
                                    const SizedBox(height: 8),
                                    Text(a.title,
                                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: kNavy)),
                                    const SizedBox(height: 4),
                                    Text(
                                      a.message,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: kMute, fontSize: 13),
                                    ),
                                    const SizedBox(height: 6),
                                    Row(children: [
                                      const Icon(Icons.place_outlined, size: 14, color: kMute),
                                      const SizedBox(width: 4),
                                      Text(_area(a), style: const TextStyle(fontSize: 11, color: kMute)),
                                    ]),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
      ),
    );
  }
}

class AdvisoryDetailScreen extends StatefulWidget {
  final Advisory advisory;
  const AdvisoryDetailScreen({super.key, required this.advisory});

  @override
  State<AdvisoryDetailScreen> createState() => _AdvisoryDetailScreenState();
}

class _AdvisoryDetailScreenState extends State<AdvisoryDetailScreen> {
  Advisory? _full;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final a = await Api.instance.getAdvisory(widget.advisory.id);
      if (mounted) setState(() => _full = a);
    } catch (_) {
      // Keep the passed-in advisory.
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Color _severityColor(String severity) {
    switch (severity) {
      case 'critical':
        return Colors.red.shade700;
      case 'warning':
        return Colors.amber.shade700;
      default:
        return Colors.blue.shade700;
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = _full ?? widget.advisory;
    final color = _severityColor(a.severity);
    return Scaffold(
      appBar: AppBar(title: const Text('Advisory')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: color),
            ),
            child: Text(
              a.severity.toUpperCase(),
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color),
            ),
          ),
          const SizedBox(height: 12),
          Text(a.title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: kNavy)),
          const SizedBox(height: 6),
          Text(
            a.areaName ?? 'All areas',
            style: const TextStyle(color: kMute, fontSize: 13),
          ),
          const SizedBox(height: 16),
          Text(a.message, style: const TextStyle(color: kNavy, height: 1.4)),
          if (a.publishedAt != null) ...[
            const SizedBox(height: 16),
            Text('Published ${a.publishedAt!.toLocal()}', style: const TextStyle(fontSize: 11, color: kMute)),
          ],
          if (a.expiresAt != null)
            Text('Expires ${a.expiresAt!.toLocal()}', style: const TextStyle(fontSize: 11, color: kMute)),
          if (_loading) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
          ],
        ],
      ),
    );
  }
}