import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:cdrrmo_app/main.dart';
import 'package:cdrrmo_app/state.dart';

void main() {
  testWidgets('shows the sign-in screen when signed out', (tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider(create: (_) => AuthState(), child: const ResqApp()),
    );
    await tester.pumpAndSettle();

    expect(find.text('TABUK RESQ'), findsOneWidget);
    expect(find.text('Log in'), findsOneWidget);
  });
}
