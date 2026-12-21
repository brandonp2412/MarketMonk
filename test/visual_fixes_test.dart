import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:market_monk/edit_ticker_page.dart';
import 'package:market_monk/utils.dart';

import 'sqlite_test_support.dart';

void main() {
  setUp(() async {
    await seedTestSqlite({});
    currency = NumberFormat.simpleCurrency(name: 'USD', locale: 'en_US');
    allRatesFromUsd['USD'] = 1;
    maskCurrencyAmounts = false;
  });

  test('narrow price axes use distinct currency labels', () {
    final labels = [
      for (var i = 0; i < 5; i++)
        fmtNativePriceAxis(147.80 + i * 0.05, 'USD', 0.20),
    ];
    expect(labels.toSet().length, 5);
    expect(labels.last, r'$148.00');
    expect(
      fmtNativePriceAxis(0.000021, 'USD', 0.000004),
      isNot(fmtNativePriceAxis(0.000022, 'USD', 0.000004)),
    );
    maskCurrencyAmounts = true;
    expect(fmtNativePriceAxis(148, 'USD', 0.20), '••••');
  });

  testWidgets('wide trade form and Save have non-overlapping bounds',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1600, 881));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: EditTickerPage()));
    await tester.pumpAndSettle();
    final amount = find.widgetWithText(TextField, 'Amount');
    final save = find.widgetWithText(FloatingActionButton, 'Save');
    expect(tester.getSize(amount).width, lessThan(760));
    expect(
      tester.getRect(save).top,
      greaterThan(tester.getRect(find.byType(ListView)).bottom),
    );
    await tester.tap(find.text('Sell'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Trade date'), findsOneWidget);
    expect(find.text('Purchased at'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('light financial colors meet 4.5:1 contrast', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFFFB52E)),
        ),
        home: Builder(
          builder: (context) {
            final bg = Theme.of(context).colorScheme.surface;
            final colors = [
              financialGainColor(context),
              financialLossColor(context),
              Theme.of(context).colorScheme.primary,
            ];
            for (final c in colors) {
              final contrast =
                  (bg.computeLuminance() + .05) / (c.computeLuminance() + .05);
              expect(contrast, greaterThanOrEqualTo(4.5));
            }
            return const SizedBox();
          },
        ),
      ),
    );
  });
}
