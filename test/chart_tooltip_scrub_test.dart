import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/market_line_chart.dart';
import 'package:material_ui/material_ui.dart';

MarketLineChartSeries _line(double base, Color color) => MarketLineChartSeries(
      points: [
        for (var i = 0; i < 20; i++)
          MarketLineChartPoint(i.toDouble(), base + i),
      ],
      color: color,
    );

Widget _chartInPages(ValueNotifier<int?> selection, PageController pages) =>
    MaterialApp(
      home: Scaffold(
        body: PageView(
          controller: pages,
          children: [
            Center(
              child: SizedBox(
                width: 400,
                height: 300,
                child: MarketLineChart(
                  series: [_line(100, Colors.blue), _line(90, Colors.red)],
                  xLabels: [for (var i = 0; i < 20; i++) '$i'],
                  pointCount: 20,
                  candleSelection: selection,
                  yLabelFormatter: (value) => value.toStringAsFixed(0),
                  tooltipRowLabel: (mark) => mark.value.toStringAsFixed(0),
                  curveLines: false,
                  curveSmoothness: 0,
                ),
              ),
            ),
            const Text('Second page'),
          ],
        ),
      ),
    );

void main() {
  tearDown(() => GestureBinding.instance.resamplingEnabled = false);

  testWidgets('a sideways drag scrubs the tooltip at once, without a hold',
      (tester) async {
    final selection = ValueNotifier<int?>(null);
    final pages = PageController();
    await tester.pumpWidget(_chartInPages(selection, pages));
    GestureBinding.instance.resamplingEnabled = true;

    final chart = tester.getRect(find.byType(MarketLineChart));
    final gesture =
        await tester.startGesture(Offset(chart.left + 120, chart.center.dy));
    final seen = <int?>[];
    final resampling = <bool>[];
    for (var step = 1; step <= 10; step++) {
      await gesture.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 16));
      seen.add(selection.value);
      resampling.add(GestureBinding.instance.resamplingEnabled);
    }

    // Once past the drag slop the tooltip moves with the finger every frame.
    final moving = seen.skip(1).toList();
    for (var i = 1; i < moving.length; i++) {
      expect(moving[i], greaterThan(moving[i - 1]!));
    }
    expect(resampling.skip(1), everyElement(isFalse));
    expect(pages.page, 0);

    await gesture.up();
    await gesture.removePointer();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pumpAndSettle();
    expect(selection.value, isNull);
    expect(GestureBinding.instance.resamplingEnabled, isTrue);
    selection.dispose();
    pages.dispose();
  });

  testWidgets('hold then drag also tracks the finger and clears on lift',
      (tester) async {
    final selection = ValueNotifier<int?>(null);
    final pages = PageController();
    await tester.pumpWidget(_chartInPages(selection, pages));
    GestureBinding.instance.resamplingEnabled = true;

    final chart = tester.getRect(find.byType(MarketLineChart));
    final gesture =
        await tester.startGesture(Offset(chart.left + 120, chart.center.dy));
    await tester.pump(const Duration(milliseconds: 600));
    final seen = <int?>[];
    for (var step = 1; step <= 6; step++) {
      await gesture.moveBy(const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 16));
      seen.add(selection.value);
    }
    for (var i = 1; i < seen.length; i++) {
      expect(seen[i], greaterThan(seen[i - 1]!));
    }
    expect(GestureBinding.instance.resamplingEnabled, isFalse);

    await gesture.up();
    await gesture.removePointer();
    await tester.pumpAndSettle();
    expect(selection.value, isNull);
    expect(GestureBinding.instance.resamplingEnabled, isTrue);
    selection.dispose();
    pages.dispose();
  });
}
