import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:kadambari/main.dart';
import 'package:kadambari/src/rust/api/simple.dart';
import 'package:kadambari/src/rust/frb_generated.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => RustLib.init());
  testWidgets('Can call rust function and render Kadambari shell', (
    WidgetTester tester,
  ) async {
    expect(greet(name: 'Tom'), 'Hello, Tom!');
    await tester.pumpWidget(const ProviderScope(child: KadambariApp()));
    expect(find.text('Kadambari'), findsOneWidget);
  });
}
