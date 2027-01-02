import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:line_chart/line_chart.dart';
import 'package:market_monk/desktop_context_menu.dart';

/// Counts point visits rather than relying on machine-specific wall time.
class _CountingPoints extends ListBase<LineChartPoint> {
  final List<LineChartPoint> _points;
  int reads = 0;
  _CountingPoints(this._points);
  @override
  int get length => _points.length;
  @override
  set length(int value) => throw UnsupportedError('immutable');
  @override
  LineChartPoint operator [](int index) {
    reads++;
    return _points[index];
  }

  @override
  void operator []=(int index, LineChartPoint value) =>
      throw UnsupportedError('immutable');
}

void main() {
  Widget chart({
    double valueOffset = 0,
    bool pageMenu = false,
    bool showRollingAverage = false,
    int pointCount = 10,
    List<LineChartSeries>? series,
    ValueChanged<int>? onTooltipIndex,
    TargetPlatform platform = TargetPlatform.linux,
    bool pickRange = false,
  }) =>
      MaterialApp(
        theme: ThemeData(platform: platform),
        home: Scaffold(
          body: DesktopContextMenu(
            actions:
                pageMenu ? [DesktopMenuAction('Refresh', () {})] : const [],
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 800,
                height: 300,
                child: LineChart(
                  series: series ??
                      [
                        LineChartSeries(
                          points: [
                            for (var i = 0; i < pointCount; i++)
                              LineChartPoint(
                                i.toDouble(),
                                i + valueOffset,
                              ),
                          ],
                          color: Colors.blue,
                        ),
                      ],
                  xLabels: List.generate(pointCount, (i) => 'Day $i'),
                  pointCount: pointCount,
                  yLabelFormatter: (value) => value.toStringAsFixed(1),
                  tooltipRowLabel: (mark) {
                    onTooltipIndex?.call(mark.index);
                    return 'Column ${mark.index}';
                  },
                  showRollingAverage: showRollingAverage,
                  pickRange: pickRange,
                  curveLines: false,
                  curveSmoothness: 0,
                  leftInset: 64,
                  rightInset: 32,
                ),
              ),
            ),
          ),
        ),
      );

  ChartScene scene(WidgetTester tester) {
    final canvas = tester.widget<ChartCanvas>(find.byType(ChartCanvas));
    return (canvas.renderer as InteractiveRenderer)
        .buildScene(const Size(800, 300));
  }

  Future<void> drag(
    WidgetTester tester,
    int first,
    int last, {
    PointerDeviceKind kind = PointerDeviceKind.mouse,
  }) async {
    final current = scene(tester);
    final start =
        current.marks.firstWhere((mark) => mark.index == first).center;
    final end = current.marks.firstWhere((mark) => mark.index == last).center;
    final gesture = await tester.startGesture(start, kind: kind);
    await gesture.moveTo(end);
    await tester.pump();
    await gesture.up();
    await tester.pump();
  }

  Future<void> resetRange(WidgetTester tester) async {
    final chartFocus = tester
        .widgetList<Focus>(find.byType(Focus))
        .firstWhere((widget) => widget.focusNode?.debugLabel == 'Chart');
    chartFocus.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
  }

  testWidgets('long irregular history projects all points in linear work',
      (tester) async {
    const count = 1500;
    final points = _CountingPoints([
      for (var i = 0; i < count; i++)
        LineChartPoint(
          (i + i ~/ 5).toDouble(),
          (i % 17).toDouble(),
          column: i,
        ),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 300,
            child: LineChart(
              series: [
                LineChartSeries(points: points, color: Colors.blue),
              ],
              xLabels: List.generate(count, (i) => 'Day $i'),
              xAxisPositions:
                  List.generate(count, (i) => (i + i ~/ 5).toDouble()),
              pointCount: count,
              yLabelFormatter: (value) => value.toStringAsFixed(1),
              tooltipRowLabel: (mark) => 'Column ${mark.index}',
              curveLines: false,
              curveSmoothness: 0,
            ),
          ),
        ),
      ),
    );
    final current = scene(tester);
    expect(current.marks.length, count);
    expect(current.marks.first.center.dx, closeTo(current.bounds!.left, 0.01));
    expect(current.marks.last.center.dx, closeTo(current.bounds!.right, 0.01));
    expect(points.reads, lessThan(count * 100));
  });

  testWidgets('keyboard selects points, filters a range and resets zoom',
      (tester) async {
    await tester.pumpWidget(chart(pickRange: true));
    final focus = tester
        .widgetList<Focus>(find.byType(Focus))
        .firstWhere((widget) => widget.focusNode?.debugLabel == 'Chart');
    focus.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(scene(tester).marks.map((mark) => mark.index).toSet(), {0, 1, 2});
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await tester.pump();
    expect(find.byTooltip('Remove filter'), findsNothing);
    expect(scene(tester).marks.length, 10);
  });

  testWidgets('only candlestick tooltips paint a date heading', (tester) async {
    final selected = ValueNotifier<int?>(0);
    addTearDown(selected.dispose);
    var titleCalls = 0;
    Widget chart(bool showCandlesticks) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 300,
              child: LineChart(
                series: [
                  LineChartSeries(
                    color: Colors.blue,
                    points: const [
                      LineChartPoint(0, 100, column: 0),
                      LineChartPoint(1, 101, column: 1),
                    ],
                  ),
                ],
                xLabels: const ['27 Oct', '28 Oct'],
                pointCount: 2,
                candles: const [
                  LineChartCandle(
                    column: 0,
                    open: 99,
                    high: 102,
                    low: 98,
                    close: 100,
                  ),
                  LineChartCandle(
                    column: 1,
                    open: 100,
                    high: 103,
                    low: 99,
                    close: 101,
                  ),
                ],
                showCandlesticks: showCandlesticks,
                stickyTooltip: showCandlesticks,
                externalSelection: selected,
                candleTooltipTitle: (_) {
                  titleCalls++;
                  return '28 Oct 2026';
                },
                candleTooltipRows: (_) => const ['O 100 H 103'],
                yLabelFormatter: (value) => '$value',
                tooltipRowLabel: (_) => r'$101 · 28 Oct',
                curveLines: false,
                curveSmoothness: 0,
              ),
            ),
          ),
        );

    await tester.pumpWidget(chart(false));
    await tester.pump();
    expect(titleCalls, 0);
    await tester.pumpWidget(chart(true));
    // Switching candlesticks changes the chart data, which resets the
    // external selection along with any zoom.
    selected.value = 0;
    await tester.pump();
    expect(titleCalls, greaterThan(0));
  });

  testWidgets('multi-series sampled and OHLC candles share line geometry',
      (tester) async {
    final source = [
      LineChartSeries(
        color: Colors.orange,
        name: 'Portfolio',
        points: [
          for (var i = 0; i < 12; i++)
            LineChartPoint(i.toDouble(), i.toDouble(), column: i),
        ],
      ),
      LineChartSeries(
        color: Colors.blue,
        name: 'Favorite',
        points: [
          for (var i = 0; i < 12; i++)
            LineChartPoint(i.toDouble(), i * 1.5, column: i),
        ],
      ),
    ];
    final candles = [
      for (var i = 0; i < 12; i++) ...[
        LineChartCandle(
          column: i,
          seriesIndex: 0,
          sampled: true,
          open: (i == 0 ? 0 : i - 1).toDouble(),
          high: i.toDouble(),
          low: (i == 0 ? 0 : i - 1).toDouble(),
          close: i.toDouble(),
        ),
        LineChartCandle(
          column: i,
          seriesIndex: 1,
          open: i * 1.5 - 0.5,
          high: i * 1.5 + 0.8,
          low: i * 1.5 - 1,
          close: i * 1.5,
        ),
      ],
    ];
    Widget app(bool show) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 300,
              width: 600,
              child: LineChart(
                series: source,
                candles: candles,
                showCandlesticks: show,
                xLabels: [for (var i = 0; i < 12; i++) 'D$i'],
                pointCount: 12,
                yLabelFormatter: (value) => '$value',
                tooltipRowLabel: (mark) => '${mark.seriesName} ${mark.value}',
                candleTooltipRows: (_) =>
                    ['Portfolio sampled', 'Favorite OHLC'],
                curveLines: false,
                curveSmoothness: 0,
              ),
            ),
          ),
        );
    await tester.pumpWidget(app(false));
    final before = scene(tester);
    await tester.pumpWidget(app(true));
    final after = scene(tester);
    expect(after.marks, hasLength(24));
    expect(after.bounds!.left, before.bounds!.left);
    expect(after.bounds!.right, before.bounds!.right);
    expect(after.bounds!.top, before.bounds!.top);
    expect(after.bounds!.bottom, before.bounds!.bottom);
    expect(after.scale!.minValue, before.scale!.minValue);
    expect(after.scale!.maxValue, before.scale!.maxValue);
    expect(
      [for (final mark in after.marks) mark.center],
      [for (final mark in before.marks) mark.center],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('candles align with calendar dates before and after zoom',
      (tester) async {
    const positions = [0.0, 4.0, 8.0];
    final boundaryKey = GlobalKey();

    Widget build((int, int)? range) => MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: 800,
                  height: 300,
                  child: LineChart(
                    series: [
                      LineChartSeries(
                        color: Colors.blue,
                        points: [
                          for (var i = 0; i < positions.length; i++)
                            LineChartPoint(
                              positions[i],
                              50,
                              column: i,
                            ),
                        ],
                      ),
                    ],
                    candles: [
                      for (var i = 0; i < positions.length; i++)
                        LineChartCandle(
                          column: i,
                          open: 20,
                          high: 60,
                          low: 10,
                          close: 50,
                        ),
                    ],
                    showCandlesticks: true,
                    xLabels: const ['Monday', 'Friday', 'Tuesday'],
                    xAxisPositions: positions,
                    xAxisBounds: (0, 12),
                    pointCount: positions.length,
                    yLabelFormatter: (value) => value.toStringAsFixed(1),
                    tooltipRowLabel: (_) => 'Value',
                    curveLines: false,
                    curveSmoothness: 0,
                    range: range,
                  ),
                ),
              ),
            ),
          ),
        );

    Future<void> expectAlignedCandles() async {
      final rendered = scene(tester);
      final capture = (await tester.runAsync(() async {
        final image = await tester
            .renderObject<RenderRepaintBoundary>(find.byKey(boundaryKey))
            .toImage(pixelRatio: 1);
        final pixels =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        final width = image.width;
        image.dispose();
        return (pixels: pixels, width: width);
      }))!;
      for (final mark in rendered.marks) {
        var painted = 0;
        final center = mark.center.dx.round();
        for (var x = center - 4; x <= center + 4; x++) {
          if (x < 0 || x >= capture.width) continue;
          for (var y = rendered.bounds!.top.ceil();
              y <= rendered.bounds!.bottom.floor();
              y++) {
            final offset = (y * capture.width + x) * 4;
            final red = capture.pixels.getUint8(offset);
            final green = capture.pixels.getUint8(offset + 1);
            final blue = capture.pixels.getUint8(offset + 2);
            if (red < 90 && green > 130 && blue > 110) painted++;
          }
        }
        expect(
          painted,
          greaterThan(20),
          reason: 'Candle for column ${mark.index} must sit on its date',
        );
      }
    }

    await tester.pumpWidget(build(null));
    await tester.pump();
    await expectAlignedCandles();

    await tester.pumpWidget(build((1, 2)));
    await tester.pump();
    expect(scene(tester).marks.map((mark) => mark.index), [1, 2]);
    await expectAlignedCandles();
  });

  testWidgets('candle and line switches preserve every chart coordinate',
      (tester) async {
    final closes = <double>[100, 106, 103, 114, 112, 119, 117, 125];
    final candles = [
      for (var i = 0; i < closes.length; i++)
        LineChartCandle(
          column: i,
          open: closes[i] - 2,
          high: closes[i] + 3,
          low: closes[i] - 5,
          close: closes[i],
        ),
    ];
    Widget build(bool showCandlesticks) => MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: Scaffold(
            body: Column(
              children: [
                SizedBox(
                  width: 800,
                  height: 300,
                  child: LineChart(
                    series: [
                      LineChartSeries(
                        points: [
                          for (var i = 0; i < closes.length; i++)
                            LineChartPoint(i.toDouble(), closes[i]),
                        ],
                        color: Colors.amber,
                      ),
                    ],
                    candles: candles,
                    showCandlesticks: showCandlesticks,
                    stickyTooltip: showCandlesticks,
                    candleTooltipTitle: (_) => '27 Oct 2026',
                    candleTooltipRows: (_) => ['O 100 H 105', 'L 95 C 101'],
                    xLabels: [for (var i = 0; i < closes.length; i++) 'D$i'],
                    pointCount: closes.length,
                    yLabelFormatter: (value) => value.toStringAsFixed(1),
                    tooltipRowLabel: (_) => 'Price',
                    curveLines: false,
                    curveSmoothness: 0,
                  ),
                ),
                const Text('Outside chart'),
              ],
            ),
          ),
        );

    PopScope<Object?> popScope() => tester.widget<PopScope<Object?>>(
          find.byWidgetPredicate((widget) => widget is PopScope<Object?>).first,
        );

    await tester.pumpWidget(build(false));
    final line = scene(tester);
    final lineCanvas = tester.getRect(find.byType(ChartCanvas));
    await tester.pumpWidget(build(true));
    final candle = scene(tester);
    expect(tester.getRect(find.byType(ChartCanvas)), lineCanvas);
    expect(candle.bounds!.left, line.bounds!.left);
    expect(candle.bounds!.right, line.bounds!.right);
    expect(candle.bounds!.top, line.bounds!.top);
    expect(candle.bounds!.bottom, line.bounds!.bottom);
    expect(candle.scale!.minValue, line.scale!.minValue);
    expect(candle.scale!.maxValue, line.scale!.maxValue);
    expect(
      [for (final mark in candle.marks) mark.center],
      [for (final mark in line.marks) mark.center],
    );

    await tester.tapAt(candle.marks[2].center);
    await tester.pump();
    expect(popScope().canPop, false);
    await tester.tap(find.text('Outside chart'));
    await tester.pump();
    expect(popScope().canPop, true);

    await tester.tapAt(candle.marks[3].center);
    await tester.pump();
    expect(popScope().canPop, false);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(popScope().canPop, true);
    expect(find.byType(ChartCanvas), findsOneWidget);

    await tester.tapAt(candle.marks[4].center);
    await tester.pump();
    await tester.pumpWidget(build(false));
    await tester.pump();
    expect(popScope().canPop, true);
    expect(scene(tester).bounds!.left, line.bounds!.left);
    expect(scene(tester).bounds!.right, line.bounds!.right);
    expect(scene(tester).bounds!.top, line.bounds!.top);
    expect(scene(tester).bounds!.bottom, line.bounds!.bottom);
  });

  testWidgets('rolling average replaces plotted values and follows zoom',
      (tester) async {
    await tester.pumpWidget(chart(showRollingAverage: true));
    expect(scene(tester).marks, hasLength(10));
    expect(
      scene(tester).marks.map((mark) => mark.value),
      [0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 4.5],
    );

    await drag(tester, 2, 7);
    expect(scene(tester).marks.map((mark) => mark.index), [2, 3, 4, 5, 6, 7]);
    expect(
      scene(tester).marks.map((mark) => mark.value),
      [2, 2.5, 3, 3.5, 4, 4.5],
    );

    await tester.pumpWidget(chart());
    expect(scene(tester).marks.map((mark) => mark.value), [2, 3, 4, 5, 6, 7]);
  });

  testWidgets('rolling average uses only the latest 20 observations',
      (tester) async {
    await tester.pumpWidget(chart(showRollingAverage: true, pointCount: 25));
    expect(scene(tester).marks, hasLength(25));
    expect(scene(tester).marks[19].value, 9.5);
    expect(scene(tester).marks[20].value, 10.5);
    expect(scene(tester).marks.last.value, 14.5);
  });

  testWidgets('mouse drag zooms in either direction and preserves indices',
      (tester) async {
    await tester.pumpWidget(chart());
    await drag(tester, 7, 2);
    expect(scene(tester).marks.map((mark) => mark.index), [2, 3, 4, 5, 6, 7]);
    expect(scene(tester).marks.first.center.dx, 64);
    expect(scene(tester).marks.last.center.dx, 768);
    // The zoomed window 2..7 quantises to a (1, 8) axis; the full range
    // 0..9 spans (0, 10), so both ends moved inward.
    expect(scene(tester).scale!.minValue, greaterThan(0));
    expect(scene(tester).scale!.maxValue, lessThan(10));
    await drag(tester, 3, 5);
    expect(scene(tester).marks.map((mark) => mark.index), [3, 4, 5]);
    await resetRange(tester);
    await tester.pump();
    expect(scene(tester).marks, hasLength(10));
  });

  testWidgets('mouse zoom drag keeps tooltip tracking the drag column',
      (tester) async {
    final tooltipIndexes = <int>[];
    await tester.pumpWidget(chart(onTooltipIndex: tooltipIndexes.add));
    final current = scene(tester);
    final start = current.marks.firstWhere((mark) => mark.index == 2).center;
    final end = current.marks.firstWhere((mark) => mark.index == 7).center;
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();

    tooltipIndexes.clear();
    await gesture.moveTo(end);
    await tester.pump();

    expect(tooltipIndexes, contains(7));
    await gesture.up();
    await tester.pump();
    expect(scene(tester).marks.map((mark) => mark.index), [2, 3, 4, 5, 6, 7]);
  });

  testWidgets('multi-line long-press scrub coalesces rapid tooltip updates',
      (tester) async {
    final tooltipIndexes = <int>[];
    final lines = [
      for (var line = 0; line < 2; line++)
        LineChartSeries(
          color: line == 0 ? Colors.blue : Colors.red,
          points: [
            for (var i = 0; i < 10; i++)
              LineChartPoint(i.toDouble(), i + line.toDouble()),
          ],
        ),
    ];
    await tester.pumpWidget(
      chart(series: lines, onTooltipIndex: tooltipIndexes.add),
    );
    final current = scene(tester);
    final start = current.marks.firstWhere((mark) => mark.index == 2).center;
    final middle = current.marks.firstWhere((mark) => mark.index == 4).center;
    final end = current.marks.firstWhere((mark) => mark.index == 7).center;
    final gesture = await tester.startGesture(start);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));

    tooltipIndexes.clear();
    await gesture.moveTo(middle);
    await gesture.moveTo(end);
    await tester.pump();
    expect(tooltipIndexes, contains(7));
    expect(tooltipIndexes, isNot(contains(4)));

    tooltipIndexes.clear();
    await gesture.moveTo(middle);
    await tester.pump();
    expect(tooltipIndexes, contains(4));
    await gesture.up();
    await tester.pump();
  });

  Future<void> rightClick(WidgetTester tester, Offset position) async {
    final gesture = await tester.startGesture(
      position,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('right click sets the start date and reset restores all points',
      (tester) async {
    await tester.pumpWidget(chart());
    await rightClick(tester, scene(tester).marks[3].center);
    expect(scene(tester).marks, hasLength(10));
    expect(find.text('Start from this date'), findsOneWidget);
    await tester.tap(find.text('Start from this date'));
    await tester.pumpAndSettle();
    expect(
      scene(tester).marks.map((mark) => mark.index),
      [3, 4, 5, 6, 7, 8, 9],
    );
    expect(scene(tester).marks.first.center.dx, 64);
    await resetRange(tester);
    await tester.pump();
    expect(scene(tester).marks, hasLength(10));
  });

  testWidgets('right click keeps the zoomed end date and ignores chart margins',
      (tester) async {
    await tester.pumpWidget(chart());
    await drag(tester, 2, 7);
    await rightClick(tester, scene(tester).marks[2].center);
    expect(scene(tester).marks.map((mark) => mark.index), [2, 3, 4, 5, 6, 7]);
    await tester.tap(find.text('Start from this date'));
    await tester.pumpAndSettle();
    expect(scene(tester).marks.map((mark) => mark.index), [4, 5, 6, 7]);
    await rightClick(tester, const Offset(20, 100));
    expect(find.text('Start from this date'), findsNothing);
    expect(scene(tester).marks.map((mark) => mark.index), [4, 5, 6, 7]);
    await rightClick(tester, scene(tester).marks.last.center);
    expect(scene(tester).marks.map((mark) => mark.index), [4, 5, 6, 7]);
  });

  testWidgets('dismissing the start date menu leaves the range unchanged',
      (tester) async {
    await tester.pumpWidget(chart());
    await rightClick(tester, scene(tester).marks[3].center);
    await tester.tapAt(const Offset(20, 280));
    await tester.pumpAndSettle();
    expect(find.text('Start from this date'), findsNothing);
    expect(scene(tester).marks, hasLength(10));
    expect(find.byTooltip('Remove filter'), findsNothing);
  });

  testWidgets(
      'chart menu wins over refresh menu even after holding right click',
      (tester) async {
    await tester.pumpWidget(chart(pageMenu: true));
    final gesture = await tester.startGesture(
      scene(tester).marks[3].center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Refresh'), findsNothing);
    expect(find.text('Start from this date'), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Start from this date'), findsOneWidget);
    expect(find.text('Refresh'), findsNothing);
    await tester.tap(find.text('Start from this date'));
    await tester.pumpAndSettle();
    expect(scene(tester).marks, hasLength(7));
    expect(find.text('Refresh'), findsNothing);
    await rightClick(tester, const Offset(400, 400));
    expect(find.text('Refresh'), findsOneWidget);
  });

  testWidgets('start date rebases comparison lines like a shorter period',
      (tester) async {
    final rawValues = <List<double>>[
      [100.0, 200, 746.5, 754, 761.5, 769, 776.5, 784, 791.5, 799],
      [10000.0, 10050, 10100, 10201, 10302, 10403, 10504, 10605, 10706, 10807],
    ];
    final lines = [
      for (var line = 0; line < rawValues.length; line++)
        LineChartSeries(
          color: line == 0 ? Colors.blue : Colors.red,
          points: [
            for (var i = 0; i < 10; i++)
              LineChartPoint(
                i.toDouble(),
                scaleToPercentChange(rawValues[line])[i],
                comparisonValue: rawValues[line][i],
              ),
          ],
        ),
    ];
    await tester.pumpWidget(chart(series: lines));
    expect(scene(tester).scale!.maxValue, greaterThan(646.5));
    await rightClick(tester, scene(tester).marks[2].center);
    await tester.tap(find.text('Start from this date'));
    await tester.pumpAndSettle();
    for (var line = 0; line < rawValues.length; line++) {
      final expected = scaleToPercentChange(rawValues[line].skip(2));
      final marks = scene(tester)
          .marks
          .where((mark) => mark.seriesIndex == line)
          .toList();
      expect(marks.first.value, 0);
      for (var i = 0; i < marks.length; i++) {
        expect(marks[i].value, closeTo(expected[i], 1e-9));
        expect(marks[i].index, i + 2);
      }
    }
    expect(scene(tester).scale!.maxValue, lessThan(10));
    await drag(tester, 4, 7);
    for (var line = 0; line < rawValues.length; line++) {
      final expected = scaleToPercentChange(
        rawValues[line].sublist(4, 8),
      );
      final marks = scene(tester)
          .marks
          .where((mark) => mark.seriesIndex == line)
          .toList();
      for (var i = 0; i < marks.length; i++) {
        expect(marks[i].value, closeTo(expected[i], 1e-9));
      }
    }
    await resetRange(tester);
    await tester.pump();
    expect(scene(tester).scale!.maxValue, greaterThan(646.5));
  });

  testWidgets('clicks and touch drags keep the full range', (tester) async {
    await tester.pumpWidget(chart());
    await drag(tester, 3, 3);
    expect(find.byTooltip('Remove filter'), findsNothing);
    await drag(tester, 2, 7, kind: PointerDeviceKind.touch);
    expect(scene(tester).marks, hasLength(10));
    expect(find.byTooltip('Remove filter'), findsNothing);
  });

  testWidgets('mobile range picker requires arming and two released taps',
      (tester) async {
    await tester.pumpWidget(chart(platform: TargetPlatform.android));
    final first = scene(tester).marks[2].center;
    final last = scene(tester).marks[7].center;

    await tester.tapAt(first);
    await tester.tapAt(last);
    await tester.pump();
    expect(scene(tester).marks, hasLength(10));
    expect(find.byKey(const Key('chart-range-start-dot')), findsNothing);

    await tester.pumpWidget(
      chart(platform: TargetPlatform.android, pickRange: true),
    );
    await tester.tapAt(first);
    await tester.pump();
    expect(find.byKey(const Key('chart-range-start-dot')), findsOneWidget);
    expect(scene(tester).marks, hasLength(10));

    await tester.tapAt(first);
    await tester.pump();
    expect(scene(tester).marks, hasLength(10));

    await tester.tapAt(last);
    await tester.pump();
    expect(scene(tester).marks.map((mark) => mark.index), [2, 3, 4, 5, 6, 7]);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byKey(const Key('chart-range-start-dot')), findsNothing);

    await tester.pump(const Duration(milliseconds: 300));
    await resetRange(tester);
    await tester.pump();
    expect(scene(tester).marks, hasLength(10));
  });

  testWidgets('mobile picker commits each point only on finger release',
      (tester) async {
    await tester.pumpWidget(
      chart(platform: TargetPlatform.android, pickRange: true),
    );
    final marks = scene(tester).marks;
    // Start off the axis floor: the lowest point sits exactly on
    // bounds.bottom, which the range-pointer hit test excludes.
    final first = await tester.startGesture(marks[1].center);
    await first.moveTo(marks[2].center);
    await tester.pump();
    expect(find.byKey(const Key('chart-range-start-dot')), findsNothing);
    await first.up();
    await tester.pump();
    expect(find.byKey(const Key('chart-range-start-dot')), findsOneWidget);
    final second = await tester.startGesture(marks[4].center);
    await second.moveTo(marks[7].center);
    await tester.pump();
    expect(scene(tester).marks, hasLength(10));
    await second.up();
    await tester.pumpAndSettle();
    expect(scene(tester).marks.map((mark) => mark.index), [2, 3, 4, 5, 6, 7]);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  for (final release in [
    const Offset(850, 150),
    const Offset(-50, 150),
    const Offset(600, -50),
    const Offset(600, 350),
  ]) {
    testWidgets('mobile picker selects end when released outside at $release',
        (tester) async {
      await tester.pumpWidget(
        chart(platform: TargetPlatform.android, pickRange: true),
      );
      final initialScene = scene(tester);
      await tester.tapAt(initialScene.marks[2].center);
      await tester.pump();
      final end = await tester.startGesture(initialScene.marks[4].center);
      await tester.pump(const Duration(milliseconds: 600));
      await end.moveTo(release);
      await tester.pump();
      expect(scene(tester).marks, hasLength(10));
      await end.up();
      await tester.pump();
      final last = ChartHitTest.nearestIndexAtX(initialScene, release.dx)!;
      final start = last < 2 ? last : 2;
      final finish = last > 2 ? last : 2;
      expect(
        scene(tester).marks.map((mark) => mark.index),
        [for (var i = start; i <= finish; i++) i],
      );
      expect(find.byKey(const Key('chart-range-start-dot')), findsNothing);
    });
  }

  testWidgets('canceling range mode clears the first selection',
      (tester) async {
    await tester.pumpWidget(
      chart(platform: TargetPlatform.android, pickRange: true),
    );
    final first = scene(tester).marks[2].center;
    await tester.tapAt(first);
    await tester.pump();
    expect(find.byKey(const Key('chart-range-start-dot')), findsOneWidget);
    await tester.pumpWidget(chart(platform: TargetPlatform.android));
    expect(find.byKey(const Key('chart-range-start-dot')), findsNothing);
    await tester.pumpWidget(
      chart(platform: TargetPlatform.android, pickRange: true),
    );
    expect(find.byKey(const Key('chart-range-start-dot')), findsNothing);
  });

  testWidgets('zoom survives rebuilds and resets when chart data changes',
      (tester) async {
    await tester.pumpWidget(chart());
    await drag(tester, 2, 7);
    await tester.pumpWidget(chart());
    expect(scene(tester).marks, hasLength(6));
    await tester.pumpWidget(chart(valueOffset: 100));
    await tester.pumpAndSettle();
    expect(scene(tester).marks, hasLength(10));
    expect(find.byTooltip('Remove filter'), findsNothing);
  });
}
