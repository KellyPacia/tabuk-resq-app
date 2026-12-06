import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../config.dart';
import '../../screens/auth/change_password_screen.dart';
import '../../state.dart';
import '../advisories/advisories_screen.dart';
import 'report_screen.dart';
import 'sos_home.dart';
import 'track_screen.dart';

class CitizenShell extends StatefulWidget {
  const CitizenShell({super.key});
  @override
  State<CitizenShell> createState() => _CitizenShellState();
}

class _CitizenShellState extends State<CitizenShell> {
  int tab = 0;
  void go(int t) => setState(() => tab = t);

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();
    final pages = [
      SosHome(onSent: () => go(2), onReport: () => go(1)),
      ReportScreen(onSent: () => go(2)),
      TrackScreen(onGoToSos: () => go(0)),
      AdvisoriesScreen(active: tab == 3),
    ];
    return Scaffold(
      appBar: AppBar(
        title: const Text(appName),
        actions: [
          IconButton(
            tooltip: 'Change password',
            icon: const Icon(Icons.lock_reset),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const ChangePasswordScreen()),
            ),
          ),
          IconButton(tooltip: 'Log out', icon: const Icon(Icons.logout), onPressed: auth.signOut),
        ],
      ),
      body: IndexedStack(index: tab, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: go,
        destinations: const [
          NavigationDestination(icon: Icon(Icons.sos), label: 'SOS'),
          NavigationDestination(icon: Icon(Icons.car_crash), label: 'Report'),
          NavigationDestination(icon: Icon(Icons.track_changes), label: 'Track'),
          NavigationDestination(icon: Icon(Icons.campaign), label: 'Advisories'),
        ],
      ),
    );
  }
}
