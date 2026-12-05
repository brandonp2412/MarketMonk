import 'package:flutter_test/flutter_test.dart';
import '../integration_test/screenshot_test.dart' as fixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('inactive portfolio tab with cash does not animate forever',
      (tester) async {
    await fixture.appWrapper(tester, cash: true);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
