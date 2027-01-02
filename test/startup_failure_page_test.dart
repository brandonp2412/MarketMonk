import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/startup_failure_page.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('startup failure page explains, retries and saves a copy', (
    tester,
  ) async {
    var retries = 0;
    var saves = 0;
    await tester.pumpWidget(
      StartupFailurePage(
        error: StateError('migration 11 to 12 failed'),
        onRetry: () async => retries++,
        saveRecoveryCopy: () async {
          saves++;
          return true;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text("Market Monk couldn't open your data"), findsOneWidget);
    expect(find.textContaining('migration 11 to 12 failed'), findsOneWidget);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(retries, 1);

    await tester.tap(find.text('Save database copy'));
    await tester.pumpAndSettle();
    expect(saves, 1);
    expect(find.text('Database copy saved'), findsOneWidget);
  });

  testWidgets('startup failure page is translated', (tester) async {
    tester.platformDispatcher.localesTestValue = const [Locale('de')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(
      StartupFailurePage(error: StateError('x'), onRetry: () async {}),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Market Monk konnte deine Daten nicht öffnen'),
      findsOneWidget,
    );
  });
}
