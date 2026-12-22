import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mechanix_terminal/features/screen/terminal_tabs_screen.dart';
import 'package:mechanix_terminal/main.dart' as app;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('end-to-end test', () {
    testWidgets('tap on the floating action button, verify counter', (
      tester,
    ) async {
      app.main();
      await tester.pumpAndSettle();

      // Verify that the app has started and the TerminalTabs widget is present
      expect(find.byType(TerminalTabs), findsOneWidget);
    });
  });
}
