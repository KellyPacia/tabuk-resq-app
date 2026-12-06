import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app_navigator.dart';
import 'screens/auth/change_password_screen.dart';
import 'screens/citizen/citizen_shell.dart';
import 'services/push_notifications.dart';
import 'screens/auth/login_screen.dart';
import 'screens/auth/splash_screen.dart';
import 'screens/responder/alerts_screen.dart';
import 'state.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  } catch (_) {
    // Firebase is unavailable (e.g. missing google-services.json in tests);
    // push notifications stay disabled.
  }
  runApp(
    ChangeNotifierProvider(create: (_) => AuthState(), child: const ResqApp()),
  );
}

class ResqApp extends StatelessWidget {
  const ResqApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'TABUK RESQ',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        navigatorKey: navigatorKey,
        home: const Gate(),
      );
}

/// Shows the splash screen while the saved session is checked, then login,
/// the resident app, or the responder app depending on who is signed in.
class Gate extends StatefulWidget {
  const Gate({super.key});

  @override
  State<Gate> createState() => _GateState();
}

class _GateState extends State<Gate> {
  @override
  void initState() {
    super.initState();
    // Fire-and-forget: the splash screen stays up until AuthState.restoring
    // turns false, whether the check succeeded, failed or found nothing.
    context.read<AuthState>().restoreSession();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthState>();
    if (auth.restoring) return const SplashScreen();
    final user = auth.user;
    if (user == null) return const LoginScreen();
    if (user.mustChangePassword) return const ChangePasswordScreen();
    return user.isApprovedResponder ? const ResponderShell() : const CitizenShell();
  }
}
