import 'dart:async';
import 'dart:convert';
import 'package:market_monk/historical_valuations.dart';

import 'package:drafter/drafter.dart';
import 'package:drift/drift.dart' show Value;
import 'package:market_monk/database.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/charts_page.dart';
import 'package:market_monk/bottom_nav.dart';
import 'package:market_monk/background_network_coordinator.dart';
import 'package:market_monk/market_chart_loading.dart';
import 'package:market_monk/market_data_store.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/main.dart';
import 'package:market_monk/market_line_chart.dart';
import 'package:market_monk/portfolio_chart_scale.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/utils.dart';
import 'package:provider/provider.dart';
import 'sqlite_test_support.dart';
import 'test_log_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'renaming historical profile preserves chart lines and combined returns',
      (tester) async {
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day - 50);
    final end = DateTime(today.year, today.month, today.day - 40);
    final asOf = DateTime(today.year, today.month, today.day - 1);
    List<dynamic> point(DateTime date, int value, int flow) =>
        [date.toIso8601String(), value, value, flow, flow];
    await seedTestSqlite({
      'accounts': ['Default', 'Closed portfolio'],
      'activeAccount': 'Default',
      'displayCurrency': 'USD',
      'chartPeriodYears': 0,
      'chartPeriodMonths': 3,
      'chartPeriodDays': 0,
      HistoricalValuationBook.storageKey: jsonEncode({
        'version': 1,
        'asOf': asOf.toIso8601String(),
        'accounts': {
          'Default': {
            'closed': false,
            'points': [
              point(start, 100, 100),
              point(end, 110, 0),
              point(asOf, 110, 0),
            ],
          },
          'Closed portfolio': {
            'closed': true,
            'points': [
              point(start, 100, 100),
              point(end, 0, -150),
              point(asOf, 5, 0),
            ],
          },
        },
        'combined': [
          point(start, 200, 200),
          point(end, 110, -150),
          point(asOf, 115, 0),
        ],
      }),
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1200);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final accounts = testAccountManager();
    await accounts.init();
    Future<void> mountChart() async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) =>
                  SettingsState(localCurrencyDetector: () async => 'USD'),
            ),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: const MaterialApp(
            home: Scaffold(body: ChartsPage(isActive: false)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Closed portfolios'));
      await tester.pumpAndSettle();
    }

    final total = find.byKey(const Key('portfolio-chart-header'));
    List<double> totalPoints() => tester
        .widget<MarketLineChart>(find.byType(MarketLineChart))
        .series
        .single
        .points
        .map((p) => p.y)
        .toList();
    Future<void> check(String name) async {
      final row = find.byKey(Key('chart-account-selector-$name'));
      expect(
        find.descendant(of: row, matching: find.text('+50.00%')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: total, matching: find.text('+32.50%')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('Realised P/L')),
        findsOneWidget,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      final closedLine = tester
          .widget<MarketLineChart>(find.byType(MarketLineChart))
          .series
          .single;
      expect(closedLine.name, name);
      expect(closedLine.points.last.y, closeTo(50, 0.001));
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    await mountChart();
    await check('Closed portfolio');
    final before = totalPoints();
    await tester.pumpWidget(const SizedBox.shrink());
    await accounts.renameAccount('Closed portfolio', 'Archived');
    await accounts.init();
    await mountChart();
    await check('Archived');
    expect(totalPoints(), before);
    await tester.pumpWidget(const SizedBox.shrink());
    final settings = await SqliteSettings.getInstance();
    await settings.setInt('chartPeriodMonths', 1);
    await mountChart();
    final chart = tester.widget<MarketLineChart>(find.byType(MarketLineChart));
    expect(chart.series.map((s) => s.name), ['Combined']);
    final row = find.byKey(const Key('chart-account-selector-Archived'));
    expect(
      find.descendant(of: row, matching: find.text('+50.00%')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('phones open closed portfolios from the chart menu', (
    tester,
  ) async {
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day - 50);
    final end = DateTime(today.year, today.month, today.day - 40);
    final asOf = DateTime(today.year, today.month, today.day - 1);
    List<dynamic> point(DateTime date, int value, int flow) =>
        [date.toIso8601String(), value, value, flow, flow];
    await seedTestSqlite({
      'accounts': ['Default', 'Closed portfolio'],
      'activeAccount': 'Default',
      'displayCurrency': 'USD',
      'chartPeriodYears': 0,
      'chartPeriodMonths': 3,
      'chartPeriodDays': 0,
      HistoricalValuationBook.storageKey: jsonEncode({
        'version': 1,
        'asOf': asOf.toIso8601String(),
        'accounts': {
          'Default': {
            'closed': false,
            'points': [
              point(start, 100, 100),
              point(end, 110, 0),
              point(asOf, 110, 0),
            ],
          },
          'Closed portfolio': {
            'closed': true,
            'points': [
              point(start, 100, 100),
              point(end, 0, -150),
              point(asOf, 5, 0),
            ],
          },
        },
        'combined': [
          point(start, 200, 200),
          point(end, 110, -150),
          point(asOf, 115, 0),
        ],
      }),
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final accounts = testAccountManager();
    await accounts.init();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MaterialApp(
          home: Scaffold(body: ChartsPage(isActive: false)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final closedRow =
        find.byKey(const Key('chart-account-selector-Closed portfolio'));
    expect(find.text('Closed portfolios'), findsNothing);
    expect(closedRow, findsNothing);
    expect(find.byKey(const Key('chart-end-label')), findsOneWidget);

    await tester.tap(find.byKey(const Key('chart-menu-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chart-menu-closed-portfolios')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('closed-portfolios-sheet')), findsOneWidget);
    await tester.tap(closedRow);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('closed-portfolios-sheet')), findsNothing);
    expect(
      tester
          .widget<MarketLineChart>(find.byType(MarketLineChart))
          .series
          .single
          .name,
      'Closed portfolio',
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('portfolio-chart-header')),
        matching: find.text('Closed portfolio'),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Incomplete accounting uses recorded values without fake return',
      (tester) async {
    await seedTestSqlite({
      'displayCurrency': 'USD',
      'chartPeriodYears': 0,
      'chartPeriodMonths': 1,
      'chartPeriodDays': 0,
    });
    final settings = await SqliteSettings.getInstance();
    await settings.setString(
      'investmentAccountingV1',
      '[["2024-01-01","Default","100.00","USD","unclassified","","statement","unknown"]]',
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1200);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Other');
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
    final start = DateTime(monday.year, monday.month, monday.day - 7);
    final end = start.add(const Duration(days: 1));
    for (final name in accounts.accounts) {
      await accounts.setIbkrConfig(
        name,
        const IbkrAccountConfig(
          enabled: true,
          baseUrl: 'https://test.example',
          token: 'test',
        ),
      );
      await accounts.cachePortfolio(
        name,
        [],
        const IbkrAccountValue(value: 120, currency: 'USD'),
        netLiquidationUsd: 120,
      );
      await accounts.cacheIbkrPerformance(
        name,
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'USD',
          startDate: start,
          startNav: 100,
          dates: [end],
          nav: const [120],
          cashFlows: const [0],
          returnDates: [end],
          returns: const [0.2],
        ),
      );
    }
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MaterialApp(
          home: Scaffold(body: ChartsPage(isActive: false)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final total = find.byKey(const Key('portfolio-chart-header'));
    expect(
      find.descendant(of: total, matching: find.textContaining('%')),
      findsNothing,
    );
    expect(
      find.text('Holdings value'),
      findsOneWidget,
    );
    final chart = tester.widget<MarketLineChart>(find.byType(MarketLineChart));
    expect(chart.series.single.name, 'Combined');
    expect(chart.yLabelFormatter(240), contains(r'$'));
    expect(chart.yLabelFormatter(240), isNot(contains('%')));
    expect(chart.series.single.points.last.y, closeTo(240, 0.01));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Combined summary reconciles account NAV and P/L',
      (tester) async {
    await seedTestSqlite({
      'displayCurrency': 'USD',
      'chartPeriodYears': 0,
      'chartPeriodMonths': 1,
      'chartPeriodDays': 0,
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1200);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('IBKR Bot');
    await accounts.addAccount('Crypto');
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
    final start = DateTime(monday.year, monday.month, monday.day - 7);
    final end = DateTime(start.year, start.month, start.day + 1);
    final amounts = <(String, double, double)>[
      ('Default', 278602.76, 9691.60),
      ('IBKR Bot', 22907.17, -431.67),
      ('Crypto', 35236.66, -3771.81),
    ];
    for (final (name, value, gain) in amounts) {
      await accounts.setIbkrConfig(
        name,
        const IbkrAccountConfig(
          enabled: true,
          baseUrl: 'https://test.example',
          token: 'test',
        ),
      );
      await accounts.cachePortfolio(
        name,
        [],
        IbkrAccountValue(value: value, currency: 'USD'),
        netLiquidationUsd: value,
      );
      await accounts.cacheIbkrPerformance(
        name,
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'USD',
          startDate: start,
          startNav: value - gain,
          dates: [end],
          nav: [value],
          cashFlows: const [0],
          returnDates: [end],
          returns: [gain / (value - gain)],
        ),
      );
    }
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MaterialApp(
          home: Scaffold(body: ChartsPage(isActive: false)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final combined = find.byKey(const Key('portfolio-chart-header'));
    final endLabel = find.byKey(const Key('chart-end-label'));
    final individualRows = [
      for (final (name, _, _) in amounts)
        find.byKey(Key('chart-account-selector-$name')),
    ];
    final labels = <String>[
      for (final row in individualRows)
        ...tester
            .widgetList<Text>(
              find.descendant(of: row, matching: find.byType(Text)),
            )
            .map((text) => text.data ?? ''),
    ];
    expect(
      labels,
      containsAll([
        '\$278,602.76',
        '\$22,907.17',
        '\$35,236.66',
        '+\$9,691.60',
        '-\$431.67',
        '-\$3,771.81',
      ]),
    );
    void expectCombined() {
      expect(
        find.descendant(
          of: endLabel,
          matching: find.text('\$336,746.59'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: combined,
          matching: find.text('+\$5,488.12'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: combined,
          matching: find.text('+1.66%'),
        ),
        findsOneWidget,
      );
    }

    expectCombined();
    final line = tester.widget<MarketLineChart>(find.byType(MarketLineChart));
    expect(line.series.single.name, 'Combined');
    expect(line.series.single.points.first.y, closeTo(331258.47, 0.01));
    expect(line.series.single.points.last.y, closeTo(336746.59, 0.01));
    final lastPoint = line.series.single.points.last;
    final tooltip = line.tooltipRowLabel(
      PlotMark(
        index: lastPoint.column!,
        seriesIndex: 0,
        seriesName: line.series.single.name,
        label: '',
        value: lastPoint.y,
        center: Offset.zero,
        region: Rect.zero,
        color: line.series.single.color,
      ),
    );
    expect(tooltip, startsWith('\$336,746.59 · '));
    expect(tooltip.split(' · '), hasLength(2));
    expect(tooltip, isNot(contains('adjusted')));
    expect(tooltip, isNot(contains('balance')));
    expect(line.yLabelFormatter(336746.59), contains('\$'));
    expect(line.yLabelFormatter(336746.59), isNot(contains('%')));
    final firstRow =
        find.byKey(Key('chart-account-selector-${amounts.first.$1}'));
    await tester.tap(firstRow);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MarketLineChart>(find.byType(MarketLineChart))
          .series
          .single
          .name,
      amounts.first.$1,
    );
    expect(tester.widget<ListTile>(firstRow).selected, isTrue);
    await tester.tap(firstRow);
    await tester.pumpAndSettle();
    expectCombined();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
      'Combined chart uses historical FX and restores account selection',
      (tester) async {
    await seedTestSqlite({
      'displayCurrency': 'USD',
      'chartPeriodYears': 0,
      'chartPeriodMonths': 1,
      'chartPeriodDays': 0,
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1200);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Second');
    await accounts.addAccount('Hidden');
    await accounts.setAccountHidden('Hidden', true);
    final start = DateTime(2026, 10, 5);
    final end = DateTime(2026, 10, 6);
    final prefs = await SqliteSettings.getInstance();
    await prefs.setDouble('historicalUsdRate_NZD_2026-10-05', 2);
    await prefs.setDouble('historicalUsdRate_NZD_2026-10-06', 1.5);
    for (final name in accounts.accounts) {
      await accounts.setIbkrConfig(
        name,
        const IbkrAccountConfig(
          enabled: true,
          baseUrl: 'https://test.example',
          token: 'test',
        ),
      );
      await accounts.cachePortfolio(
        name,
        [],
        const IbkrAccountValue(value: 100, currency: 'USD'),
        netLiquidationUsd: 100,
      );
      await accounts.cacheIbkrPerformance(
        name,
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'NZD',
          startDate: start,
          startNav: 100,
          dates: [end],
          nav: const [150],
          cashFlows: const [0],
          returnDates: [end],
          returns: const [0.5],
        ),
      );
    }
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MaterialApp(
          home: Scaffold(body: ChartsPage(isActive: false)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('chart-account-selector-combined')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('portfolio-chart-header')),
        matching: find.text('Total'),
      ),
      findsOneWidget,
    );
    List<double> points() => tester
        .widget<MarketLineChart>(find.byType(MarketLineChart))
        .series
        .single
        .points
        .map((p) => p.y)
        .toList();
    List<String> names() => tester
        .widget<MarketLineChart>(find.byType(MarketLineChart))
        .series
        .map((s) => s.name)
        .toList();
    expect(names(), ['Combined']);
    final totalPoints = points();
    expect(totalPoints.first, closeTo(100, 1e-5));
    expect(totalPoints.last, closeTo(200, 1e-5));
    expect(accounts.activeAccount, 'Default');
    final row = find.byKey(const Key('chart-account-selector-Default'));
    final rowPointer = find.ancestor(
      of: row,
      matching: find.byType(IgnorePointer),
    );
    expect(tester.widget<IgnorePointer>(rowPointer.first).ignoring, false);
    expect(tester.widget<ListTile>(row).selected, isFalse);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(names(), ['Default']);
    expect(tester.widget<ListTile>(row).selected, isTrue);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(names(), ['Combined']);
    expect(points(), totalPoints);
    expect(tester.widget<ListTile>(row).selected, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'Combined chart retains NAV values without broker cash-flow history',
      (tester) async {
    await seedTestSqlite({
      'displayCurrency': 'USD',
      'chartPeriodYears': 0,
      'chartPeriodMonths': 1,
      'chartPeriodDays': 0,
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1200);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Second');
    await accounts.addAccount('Hidden');
    await accounts.setAccountHidden('Hidden', true);
    final start = DateTime(2026, 10, 5);
    final end = DateTime(2026, 10, 6);
    final prefs = await SqliteSettings.getInstance();
    await prefs.setDouble('historicalUsdRate_NZD_2026-10-05', 2);
    await prefs.setDouble('historicalUsdRate_NZD_2026-10-06', 1.5);
    for (final name in accounts.accounts) {
      await accounts.setIbkrConfig(
        name,
        const IbkrAccountConfig(
          enabled: true,
          baseUrl: 'https://test.example',
          token: 'test',
        ),
      );
      await accounts.cachePortfolio(
        name,
        [],
        const IbkrAccountValue(value: 100, currency: 'USD'),
        netLiquidationUsd: 100,
      );
      await accounts.cacheIbkrPerformance(
        name,
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'NZD',
          startDate: start,
          startNav: 100,
          dates: [end],
          nav: const [150],
          cashFlows: const [],
          returnDates: [end],
          returns: const [],
        ),
      );
    }
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MaterialApp(
          home: Scaffold(body: ChartsPage(isActive: false)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final combined =
        tester.widget<MarketLineChart>(find.byType(MarketLineChart));
    expect(combined.series.single.name, 'Combined');
    expect(combined.series.single.points.first.y, 100);
    expect(combined.series.single.points.last.y, 200);
    expect(accounts.activeAccount, 'Default');
    final row = find.byKey(const Key('chart-account-selector-Default'));
    await tester.tap(row);
    await tester.pump();
    expect(find.byType(MarketChartLoading), findsNothing);
    expect(find.byType(MarketLineChart), findsOneWidget);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MarketLineChart>(find.byType(MarketLineChart))
          .series
          .map((s) => s.name),
      ['Default'],
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MarketLineChart>(find.byType(MarketLineChart))
          .series
          .single
          .name,
      'Combined',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Combined missing overlap draws each portfolio under the total',
      (tester) async {
    await seedTestSqlite({
      'displayCurrency': 'USD',
      'chartPeriodYears': 0,
      'chartPeriodMonths': 1,
      'chartPeriodDays': 0,
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1200);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Second');
    await accounts.addAccount('Hidden');
    await accounts.setAccountHidden('Hidden', true);
    final start = DateTime(2026, 10, 5);
    final end = DateTime(2026, 10, 6);
    final prefs = await SqliteSettings.getInstance();
    await prefs.setDouble('historicalUsdRate_NZD_2026-10-05', 2);
    await prefs.setDouble('historicalUsdRate_NZD_2026-10-06', 1.5);
    for (final name in accounts.accounts) {
      await accounts.setIbkrConfig(
        name,
        const IbkrAccountConfig(
          enabled: true,
          baseUrl: 'https://test.example',
          token: 'test',
        ),
      );
      await accounts.cachePortfolio(
        name,
        [],
        const IbkrAccountValue(value: 100, currency: 'USD'),
        netLiquidationUsd: 100,
      );
      await accounts.cacheIbkrPerformance(
        name,
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'NZD',
          startDate:
              name == 'Second' ? start.add(const Duration(days: 20)) : start,
          startNav: 100,
          dates: [name == 'Second' ? end.add(const Duration(days: 20)) : end],
          nav: const [150],
          cashFlows: const [0],
          returnDates: [
            name == 'Second' ? end.add(const Duration(days: 20)) : end,
          ],
          returns: const [0.5],
        ),
      );
    }
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MaterialApp(
          home: Scaffold(body: ChartsPage(isActive: false)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Combined history unavailable'), findsNothing);
    expect(find.text('All portfolios are hidden'), findsNothing);
    expect(
      tester
          .widget<MarketLineChart>(find.byType(MarketLineChart))
          .series
          .map((s) => s.name),
      isNot(contains('Combined')),
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('portfolio-chart-header')),
        matching: find.text('Total'),
      ),
      findsOneWidget,
    );
    expect(accounts.activeAccount, 'Default');
    await tester.tap(find.byKey(const Key('chart-account-selector-Second')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MarketLineChart>(find.byType(MarketLineChart))
          .series
          .map((s) => s.name),
      ['Second'],
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('portfolio comparison scaling normalizes different account sizes', () {
    final large = scalePortfolioSeriesForComparison([100000, 110000]);
    final small = scalePortfolioSeriesForComparison([1000, 1200]);
    expect(large[0], closeTo(0, 1e-9));
    expect(large[1], closeTo(10, 1e-9));
    expect(small[0], closeTo(0, 1e-9));
    expect(small[1], closeTo(20, 1e-9));
  });

  for (final width in [400.0, 1400.0]) {
    testWidgets('Charts menu selects currency and opens settings at $width',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await seedTestSqlite({
        'visibleCurrencies': ['NZD', 'USD'],
        'displayCurrency': 'NZD',
      });
      final accounts = testAccountManager();
      await accounts.init();
      final settings = SettingsState(localCurrencyDetector: () async => 'NZD');
      await settings.initialized;
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final menu = find.byKey(const Key('chart-menu-button'));
      expect(find.byType(DropdownButton<String>), findsNothing);
      if (width >= 1400) {
        expect(menu, findsNothing);
        final currencies = find.byKey(const Key('chart-currency-buttons'));
        expect(currencies, findsOneWidget);
        await tester.tap(
          find.descendant(of: currencies, matching: find.text('USD')),
        );
        await tester.pumpAndSettle();
        expect(settings.displayCurrency, 'USD');
        final selector = tester.widget<SegmentedButton<String>>(
          find.descendant(
            of: currencies,
            matching: find.byType(SegmentedButton<String>),
          ),
        );
        expect(selector.selected, {'USD'});
      } else {
        expect(menu, findsOneWidget);
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('NZD'), findsOneWidget);
        expect(find.text('USD'), findsOneWidget);
        final selected = tester.widget<CheckedPopupMenuItem<String>>(
          find.widgetWithText(CheckedPopupMenuItem<String>, 'NZD'),
        );
        expect(selected.checked, true);
        await tester.tap(
          find.widgetWithText(CheckedPopupMenuItem<String>, 'USD'),
        );
        await tester.pumpAndSettle();
        expect(settings.displayCurrency, 'USD');
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('Filter range'), findsOneWidget);
        await tester.tap(find.byKey(const Key('chart-menu-filter-range')));
        await tester.pump();
        expect(find.byType(SnackBar), findsNothing);
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('Cancel picking'), findsOneWidget);
        await tester.tap(find.byKey(const Key('chart-menu-filter-range')));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const Key('chart-settings-button')), findsOneWidget);
      await tester.tap(find.byKey(const Key('chart-settings-button')));
      await tester.pumpAndSettle();
      expect(find.text('Appearance'), findsWidgets);
      expect(tester.takeException(), null);
    });
  }

  for (final useSystemBack in [false, true]) {
    testWidgets(
        'favorite context chart returns to portfolio with ${useSystemBack ? 'system back' : 'back button'}',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await seedTestSqlite({
        'favoriteStocks': ['VOO'],
      });
      final accounts = testAccountManager();
      await accounts.init();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => SettingsState(
                localCurrencyDetector: () async => 'USD',
              ),
            ),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.linux),
            home: const Scaffold(body: ChartsPage(isActive: false)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back'), findsNothing);
      final favorite = find.text('VOO');
      expect(favorite, findsOneWidget);
      await tester.tap(favorite, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open chart'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SearchBar>(find.byType(SearchBar)).controller!.text,
        'VOO',
      );
      expect(find.byTooltip('Back'), findsOneWidget);
      if (useSystemBack) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.byTooltip('Back'));
      }
      await tester.pumpAndSettle();
      expect(find.byTooltip('Back'), findsNothing);
      expect(
        tester.widget<SearchBar>(find.byType(SearchBar)).controller!.text,
        isEmpty,
      );
      expect(find.text('VOO'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('mobile portfolio rows scroll clear of the floating dock',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('IBKR Bot');
    await accounts.addAccount('Crypto');
    await accounts.addAccount('Retirement');
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SettingsState(
              localCurrencyDetector: () async => 'USD',
            ),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final scroll = find.byKey(const Key('charts-main-scroll'));
    final spacer = find.byKey(const Key('charts-bottom-nav-spacer'));
    final lastRow = find.byKey(const Key('chart-account-selector-Retirement'));
    final dock = find.byType(BottomNav);
    expect(scroll, findsOneWidget);
    expect(spacer, findsOneWidget);
    expect(tester.getSize(spacer).height, bottomNavScrollClearance);
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: scroll, matching: find.byType(Scrollable)).first,
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    await tester.drag(scroll, const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
    expect(
      tester.getBottomLeft(lastRow).dy,
      lessThan(tester.getTopLeft(dock).dy),
    );
    expect(tester.takeException(), null);
  });

  testWidgets('startup loads broker history before slow local candle sync',
      (tester) async {
    await seedTestSqlite({
      'chartPeriodYears': 1,
      'chartPeriodMonths': 0,
      'chartPeriodDays': 0,
    });
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Local');
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'test-token',
      ),
    );
    final localSync = Completer<void>();
    var brokerLoads = 0;
    var localSyncs = 0;
    addTearDown(() {
      if (!localSync.isCompleted) localSync.complete();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ChartsPage(
              ibkrLoader: (_) async {
                brokerLoads++;
                throw StateError('Offline broker');
              },
              ibkrPerformanceLoader: (_, __) async =>
                  throw StateError('Offline broker'),
              localCandleSyncer: (_) {
                localSyncs++;
                return localSync.future;
              },
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 30 && (brokerLoads == 0 || localSyncs == 0); i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      brokerLoads,
      greaterThan(0),
      reason: 'A slow local sync must not hold broker history hostage',
    );
    expect(localSyncs, 1);
    expect(localSync.isCompleted, isFalse);
    localSync.complete();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
  });

  testWidgets('inactive kept-alive charts do not fetch in background',
      (tester) async {
    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'secret-token',
      ),
    );
    var portfolioLoads = 0;
    var performanceLoads = 0;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SettingsState(
              localCurrencyDetector: () async => 'USD',
            ),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ChartsPage(
              isActive: false,
              ibkrLoader: (_) async {
                portfolioLoads++;
                throw StateError('inactive chart fetched portfolio');
              },
              ibkrPerformanceLoader: (_, __) async {
                performanceLoads++;
                throw StateError('inactive chart fetched performance');
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(portfolioLoads, 0);
    expect(performanceLoads, 0);
  });

  // Regression test for issue #35: the chart page's first frame can be laid
  // out with degenerate constraints (e.g. before the Linux window reaches its
  // real size). The search-bar overlay height must be re-measured once the
  // window resizes, otherwise the time chips stay stuck under the search bar.
  testWidgets(
    'time chips stay below the search bar after a degenerate first frame',
    (WidgetTester tester) async {
      await seedTestSqlite({});
      final accounts = testAccountManager();

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(400, 30);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => SettingsState(
                localCurrencyDetector: () async => 'USD',
              ),
            ),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pump();

      // The temporarily tiny layout must not build the search overlay and
      // therefore must not report a RenderFlex overflow.
      expect(tester.takeException(), null);

      tester.view.physicalSize = const Size(800, 600);
      await tester.pump();
      await tester.pump();

      final searchBottom = tester.getBottomLeft(find.byType(SearchBar)).dy;
      final chipTop = tester.getTopLeft(find.text('5d')).dy;
      expect(chipTop, greaterThanOrEqualTo(searchBottom));

      // The final scrollable child clears the floating navigation dock.
      final spacer = find.byKey(const Key('charts-bottom-nav-spacer'));
      expect(spacer, findsOneWidget);
      expect(tester.getSize(spacer).height, bottomNavScrollClearance);

      // Pull-to-refresh belongs to the full-height scroll view behind the
      // floating search bar, so its indicator must start below the overlay.
      final refreshIndicator = tester.widget<RefreshIndicator>(
        find.byType(RefreshIndicator).first,
      );
      expect(refreshIndicator.edgeOffset, greaterThanOrEqualTo(searchBottom));
      expect(
        refreshIndicator.edgeOffset + refreshIndicator.displacement,
        greaterThan(searchBottom + 20),
      );
      expect(find.text('Refresh'), findsNothing);

      await tester.drag(find.byType(ListView).first, const Offset(0, 240));
      // A real downward drag can activate RefreshIndicator. Assert its final
      // settled state rather than incorrectly requiring zero activity during
      // the gesture itself.
      await tester.pumpAndSettle();
      expect(find.byType(RefreshProgressIndicator), findsNothing);
    },
  );

  testWidgets(
    'cached IBKR chart waits for the saved period before rendering',
    (WidgetTester tester) async {
      await seedTestSqlite({
        'ibkrAccountConfigs':
            '{"Default":{"enabled":true,"baseUrl":"https://ibkr.example.test","token":"secret-token"}}',
        'ibkrHistorySeeded:https://ibkr.example.test:Default:VOO': true,
        'chartPeriodYears': 0,
        'chartPeriodMonths': 1,
        'chartPeriodDays': 0,
      });
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1200, 1000);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final accounts = testAccountManager();
      await accounts.init();
      await accounts.cachePortfolio(
        'Default',
        [
          Position(
            symbol: 'VOO',
            name: 'VANGUARD S&P 500 ETF',
            nativeCurrency: 'USD',
            netShares: 10,
            avgCost: 500,
            currentPrice: 550,
            firstBuyDate: DateTime(2025),
            lastBuyDate: DateTime(2026),
          ),
        ],
        const IbkrAccountValue(value: 10000, currency: 'NZD'),
        netLiquidationUsd: 5750,
      );
      await accounts.cacheIbkrPerformance(
        'Default',
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'NZD',
          startDate: DateTime(2025, 10, 1),
          startNav: 9000,
          dates: [
            DateTime(2026, 9, 21),
            DateTime(2026, 9, 22),
            DateTime(2026, 9, 23),
            DateTime(2026, 9, 24),
            DateTime(2026, 9, 25),
            DateTime(2026, 9, 26),
            DateTime(2026, 9, 27),
            DateTime(2026, 9, 28),
            DateTime(2026, 9, 29),
            DateTime(2026, 9, 30),
          ],
          nav: const [
            9100,
            9200,
            9300,
            9400,
            9500,
            9600,
            9700,
            9800,
            9900,
            10000,
          ],
          returnDates: [
            DateTime(2025, 10, 1),
            DateTime(2026, 9, 30),
          ],
          returns: const [0, 0.1111],
        ),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => SettingsState(
                localCurrencyDetector: () async => 'USD',
              ),
            ),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ChartsPage(
                ibkrLoader: (_) async =>
                    throw StateError('fresh portfolio fetch should not block'),
                ibkrPerformanceLoader: (config, period) async =>
                    throw StateError(
                  'fresh performance fetch should not block',
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.byType(MarketLineChart), findsNothing);
      expect(find.byType(MarketChartLoading), findsNothing);

      await tester.pump();

      final chart = tester.widget<MarketLineChart>(
        find.byType(MarketLineChart),
      );
      final cachedSpots = chart.series.single.points;
      expect(cachedSpots, hasLength(9));
      expect(cachedSpots.first.y, closeTo(9000 / (10000 / 5750), 1e-6));
      expect(find.bySemanticsLabel('Loading portfolio'), findsNothing);

      final lastSpot = cachedSpots.last;
      final tooltip = chart.tooltipRowLabel(
        PlotMark(
          index: lastSpot.column!,
          seriesIndex: 0,
          seriesName: chart.series.single.name,
          label: '',
          value: lastSpot.y,
          center: Offset.zero,
          region: Rect.zero,
          color: chart.series.single.color,
        ),
      );
      expect(
        tooltip,
        matches(RegExp(r'^\$[\d,.]+ · \d{1,2}/\d{1,2}/\d{2}$')),
      );
      expect(tooltip, isNot(contains('\n')));

      await tester.pumpAndSettle();
    },
  );

  testWidgets('tapping a portfolio on phones shows only it, then the total', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({
      'ibkrAccountConfigs':
          '{"Default":{"enabled":true,"baseUrl":"https://ibkr.example.test","token":"secret-token"}}',
      'chartPeriodYears': 1,
      'chartPeriodMonths': 0,
      'chartPeriodDays': 0,
    });
    final now = DateTime.now();
    cacheSymbolMeta('VOO', 'USD');
    await seedTestCandle('VOO', now.subtract(const Duration(days: 800)), 100);
    await seedTestCandle('VOO', now, 105);
    backgroundNetworkCoordinator.resetDiagnostics();
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.cachePortfolio(
      'Default',
      [
        Position(
          symbol: 'VOO',
          name: 'VANGUARD S&P 500 ETF',
          nativeCurrency: 'USD',
          netShares: 1,
          avgCost: 100,
          currentPrice: 105,
          firstBuyDate: DateTime.now().subtract(const Duration(days: 25)),
          lastBuyDate: DateTime.now().subtract(const Duration(days: 25)),
        ),
      ],
      const IbkrAccountValue(value: 105, currency: 'USD'),
      netLiquidationUsd: 105,
    );
    await accounts.cacheIbkrPerformance(
      'Default',
      IbkrPerformanceSeries(
        period: '1Y',
        measure: 'TWR',
        currency: 'USD',
        startDate: DateTime.now().subtract(const Duration(days: 25)),
        startNav: 100,
        dates: [
          DateTime.now().subtract(const Duration(days: 20)),
          DateTime.now().subtract(const Duration(days: 10)),
        ],
        nav: const [101, 105],
        returnDates: [
          DateTime.now().subtract(const Duration(days: 25)),
          DateTime.now().subtract(const Duration(days: 10)),
        ],
        returns: const [0, 0.05],
      ),
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ChartsPage(
              ibkrLoader: (_) async => throw StateError('offline'),
              ibkrPerformanceLoader: (config, period) async =>
                  throw StateError('offline'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(MarketLineChart), findsOneWidget);
    final selector = find.byKey(const Key('chart-account-selector-Default'));
    await tester.ensureVisible(selector);
    await tester.tap(selector);
    await tester.pumpAndSettle();

    // Showing only one portfolio keeps its line and highlights its row.
    expect(find.text('All portfolios are hidden'), findsNothing);
    expect(find.byType(MarketLineChart), findsOneWidget);
    expect(
      tester
          .widget<MarketLineChart>(find.byType(MarketLineChart))
          .series
          .single
          .name,
      'Default',
    );
    expect(tester.widget<ListTile>(selector).selected, isTrue);

    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(tester.widget<ListTile>(selector).selected, isFalse);
    expect(find.byType(MarketLineChart), findsOneWidget);
    expect(tester.takeException(), null);
    expect(
      backgroundNetworkCoordinator.startedCount(RequestCategory.ibkrHistorical),
      0,
    );
    expect(
      backgroundNetworkCoordinator.startedCount(RequestCategory.yahooCandles),
      0,
    );
  });

  testWidgets(
    'IBKR chart does not synthesize a current-day point from live NAV',
    (WidgetTester tester) async {
      await seedTestSqlite({
        'ibkrAccountConfigs':
            '{"Default":{"enabled":true,"baseUrl":"https://ibkr.example.test","token":"secret-token"}}',
        'chartPeriodYears': 0,
        'chartPeriodMonths': 1,
        'chartPeriodDays': 0,
      });
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1200, 1000);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        allRatesFromUsd.remove('NZD');
      });

      allRatesFromUsd['NZD'] = 1.7;
      final accounts = testAccountManager();
      await accounts.init();
      final historyStart = DateTime(2026, 9, 23);
      await accounts.cachePortfolio(
        'Default',
        [
          Position(
            symbol: 'VOO',
            name: 'VANGUARD S&P 500 ETF',
            nativeCurrency: 'USD',
            netShares: 10,
            avgCost: 500,
            currentPrice: 550,
            firstBuyDate: DateTime(2025),
            lastBuyDate: DateTime(2026),
          ),
        ],
        const IbkrAccountValue(value: 10000, currency: 'NZD'),
      );
      await accounts.cacheIbkrPerformance(
        'Default',
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'NZD',
          startDate: historyStart,
          startNav: 9000,
          dates: [DateTime(2026, 9, 24), DateTime(2026, 9, 25)],
          nav: const [9200, 9500],
          returnDates: [historyStart, DateTime(2026, 9, 25)],
          returns: const [0, 0.05],
        ),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => SettingsState(
                localCurrencyDetector: () async => 'USD',
              ),
            ),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: const MaterialApp(
            home: Scaffold(body: ChartsPage()),
          ),
        ),
      );
      await tester.pump();

      final chart =
          tester.widget<MarketLineChart>(find.byType(MarketLineChart));
      final spots = chart.series.single.points;
      expect(spots, hasLength(3));
      expect(spots.last.y, closeTo(9500 / 1.7, 1e-6));

      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'IBKR chart appends broker as-of NAV after stale performance history',
    (WidgetTester tester) async {
      await seedTestSqlite({
        'ibkrAccountConfigs':
            '{"Default":{"enabled":true,"baseUrl":"https://ibkr.example.test","token":"secret-token"}}',
        'chartPeriodYears': 0,
        'chartPeriodMonths': 1,
        'chartPeriodDays': 0,
      });
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1200, 1000);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        allRatesFromUsd.remove('NZD');
      });

      allRatesFromUsd['NZD'] = 1.7;
      final accounts = testAccountManager();
      await accounts.init();
      final historyStart = DateTime(2026, 9, 23);
      await accounts.cachePortfolio(
        'Default',
        [
          Position(
            symbol: 'VOO',
            name: 'VANGUARD S&P 500 ETF',
            nativeCurrency: 'USD',
            netShares: 10,
            avgCost: 500,
            currentPrice: 550,
            firstBuyDate: DateTime(2025),
            lastBuyDate: DateTime(2026),
          ),
        ],
        const IbkrAccountValue(value: 10000, currency: 'NZD'),
        asOfDate: DateTime(2026, 10, 5),
      );
      await accounts.cacheIbkrPerformance(
        'Default',
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'NZD',
          startDate: historyStart,
          startNav: 9000,
          dates: [DateTime(2026, 9, 24), DateTime(2026, 9, 25)],
          nav: const [9200, 9500],
          returnDates: [historyStart, DateTime(2026, 9, 25)],
          returns: const [0, 0.05],
        ),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => SettingsState(
                localCurrencyDetector: () async => 'USD',
              ),
            ),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: const MaterialApp(
            home: Scaffold(body: ChartsPage()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final chart =
          tester.widget<MarketLineChart>(find.byType(MarketLineChart));
      final spots = chart.series.single.points;
      expect(spots, hasLength(4));
      expect(spots.last.y, closeTo(10000 / 1.7, 1e-6));
      expect(find.textContaining('Indicative valuation'), findsNothing);
      expect(find.textContaining('official'), findsNothing);

      await tester.pumpAndSettle();
    },
  );

  testWidgets('IBKR chart retries broker history without synthetic fallback', (
    WidgetTester tester,
  ) async {
    await seedTestSqlite({
      'ibkrAccountConfigs':
          '{"Default":{"enabled":true,"baseUrl":"https://ibkr.example.test","token":"secret-token"}}',
      'ibkrHistorySeeded:https://ibkr.example.test:Default:VOO': true,
      'displayCurrency': 'NZD',
      'visibleCurrencies': ['NZD'],
      'exchangeRate_NZD': 1.7,
    });
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1200, 1000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final accounts = testAccountManager();
    await accounts.init();
    final cachedPosition = Position(
      symbol: 'VOO',
      name: 'VANGUARD S&P 500 ETF',
      nativeCurrency: 'USD',
      netShares: 10,
      avgCost: 500,
      currentPrice: 550,
      firstBuyDate: DateTime(2025),
      lastBuyDate: DateTime(2026),
    );
    await accounts.cachePortfolio(
      'Default',
      [cachedPosition],
      const IbkrAccountValue(value: 10000, currency: 'NZD'),
      netLiquidationUsd: 5750,
    );
    final now = DateTime.now();
    await seedTestCandle(
      'VOO',
      DateTime(now.year, now.month, now.day - 20),
      500,
    );
    await seedTestCandle(
      'VOO',
      DateTime(now.year, now.month, now.day),
      550,
    );

    var ibkrLoads = 0;
    Future<IbkrPortfolioSnapshot> loader(IbkrAccountConfig _) async {
      ibkrLoads++;
      return const IbkrPortfolioSnapshot(
        account: '****6552',
        positions: [
          IbkrPosition(
            symbol: 'VOO',
            securityType: 'STK',
            currency: 'USD',
            exchange: 'ARCA',
            conid: 1,
            quantity: 10,
            marketPrice: 550,
            marketValue: 5500,
            averageCost: 500,
            unrealizedPnl: 500,
            realizedPnl: 0,
          ),
        ],
        summary: {
          'netliquidation': {'value': 10100, 'currency': 'NZD'},
          'netliquidationbycurrency:usd': {'value': 5800, 'currency': 'USD'},
        },
        ledger: {},
      );
    }

    silenceTalkerForTest();
    var performanceLoads = 0;
    var performanceAvailable = false;
    Future<IbkrPerformanceSeries> performanceLoader(
      IbkrAccountConfig _,
      String period,
    ) async {
      performanceLoads++;
      expectSync(period, '1Y');
      if (!performanceAvailable) {
        throw StateError('reporting temporarily unavailable');
      }
      return IbkrPerformanceSeries(
        period: period,
        measure: 'TWR',
        currency: 'NZD',
        startDate: DateTime(2025, 9, 30),
        startNav: 300000,
        dates: [DateTime(2026, 9, 29)],
        nav: const [333989.91],
        returnDates: [DateTime(2025, 9, 30), DateTime(2026, 9, 29)],
        returns: const [0, 0.1169],
      );
    }

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SettingsState(
              localCurrencyDetector: () async => 'USD',
            ),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ChartsPage(
              ibkrLoader: loader,
              ibkrPerformanceLoader: performanceLoader,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(ibkrLoads, 0);
    expect(find.textContaining('10,000'), findsWidgets);
    expect(allRatesFromUsd['NZD'], closeTo(10000 / 5750, 1e-9));
    final failedPerformanceLoads = performanceLoads;
    expect(failedPerformanceLoads, greaterThan(0));
    expect(find.text('History unavailable'), findsNothing);
    expect(find.text('—'), findsWidgets);
    expect(find.textContaining('% holdings'), findsNothing);

    final accountSelector = find.byKey(
      const Key('chart-account-selector-Default'),
    );
    expect(accountSelector, findsOneWidget);
    final accountTile = tester.widget<ListTile>(accountSelector);
    expect(accountTile.onTap, isNotNull);

    await tester.tap(accountSelector);
    await tester.pumpAndSettle();
    // Showing one portfolio never greys out its row.
    final rowOpacity = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: accountSelector,
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(rowOpacity.opacity, 1.0);
    expect(tester.widget<ListTile>(accountSelector).selected, isTrue);

    await tester.tap(accountSelector);
    await tester.pumpAndSettle();

    performanceAvailable = true;
    accounts.requestIbkrRefresh();
    await tester.pumpAndSettle();

    expect(performanceLoads, greaterThan(failedPerformanceLoads));
    expect(ibkrLoads, 1);
    expect(find.textContaining('10,100'), findsWidgets);
    expect(allRatesFromUsd['NZD'], closeTo(10100 / 5800, 1e-9));
    expect(
      find.descendant(
        of: find.byKey(const Key('chart-account-selector-Default')),
        matching: find.text('+11.33%'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('TWR'), findsNothing);
    expect(find.text('History unavailable'), findsNothing);

    final refreshedIbkrLoads = ibkrLoads;
    final refreshedPerformanceLoads = performanceLoads;
    await tester.tap(find.text('5d'));
    await tester.pumpAndSettle();
    expect(performanceLoads, refreshedPerformanceLoads);

    final successfulPerformanceLoads = performanceLoads;
    await tester.tap(find.text('10y'));
    await tester.pumpAndSettle();
    expect(find.text('History unavailable'), findsNothing);
    expect(find.textContaining('10,100'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(const Key('chart-account-selector-Default')),
        matching: find.text('+11.33%'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Earlier history unavailable'), findsNothing);
    final longRange =
        tester.widget<MarketLineChart>(find.byType(MarketLineChart));
    expect(longRange.series.single.points, hasLength(2));
    expect(longRange.xAxisBounds, isNull);
    expect(
      longRange.xAxisPositions!.first,
      longRange.series.single.points.first.x,
    );
    expect(
      longRange.xAxisPositions!.last,
      longRange.series.single.points.last.x,
    );

    expect(ibkrLoads, refreshedIbkrLoads);
    expect(performanceLoads, successfulPerformanceLoads);
  });

  testWidgets('local account moves on from its record at the latest price',
      (tester) async {
    final now = DateTime.now();
    DateTime daysAgo(int days) => DateTime(now.year, now.month, now.day - days);
    List<dynamic> point(DateTime date, int value) =>
        [date.toIso8601String(), value, value, 0, 0];
    await seedTestSqlite({
      'displayCurrency': 'USD',
      'chartPeriodYears': 0,
      'chartPeriodMonths': 3,
      'chartPeriodDays': 0,
      HistoricalValuationBook.storageKey: jsonEncode({
        'version': 1,
        'asOf': daysAgo(10).toIso8601String(),
        'accounts': {
          'Default': {
            'closed': false,
            'points': [point(daysAgo(20), 100), point(daysAgo(10), 100)],
          },
        },
        'combined': [point(daysAgo(20), 100), point(daysAgo(10), 100)],
      }),
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1200);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      allRatesFromUsd.remove('NZD');
    });
    allRatesFromUsd['NZD'] = 1;
    final accounts = testAccountManager();
    await accounts.init();
    await testDatabase.upsertSymbolMetadata(
      symbol: 'VOO',
      currency: 'USD',
      cachedAt: DateTime.now(),
    );
    await seedTestTrade(
      symbol: 'VOO',
      name: 'VOO',
      quantity: 1,
      price: 100,
      tradeType: 'buy',
      tradeDate: daysAgo(20),
    );
    for (var days = 20; days >= 1; days--) {
      await testDatabase.into(testDatabase.candles).insertOnConflictUpdate(
            CandlesCompanion.insert(
              symbol: 'VOO',
              date: daysAgo(days),
              close: Value(days > 5 ? 100 : 150),
              rawCurrency: const Value('USD'),
            ),
          );
    }
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(body: ChartsPage(localCandleSyncer: (_) async {})),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final key in [
      const Key('chart-account-selector-Default'),
      const Key('chart-end-label'),
    ]) {
      expect(
        find.descendant(
          of: find.byKey(key),
          matching: find.text(fmtCurrency(150)),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets('negative portfolio profit and percentage use the same color',
      (tester) async {
    await seedTestSqlite({
      'ibkrAccountConfigs':
          '{"Default":{"enabled":true,"baseUrl":"https://ibkr.example.test","token":"secret-token"}}',
      'chartPeriodYears': 0,
      'chartPeriodMonths': 2,
      'chartPeriodDays': 0,
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1056, 1046);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final accounts = testAccountManager();
    await accounts.init();
    await accounts.cachePortfolio(
      'Default',
      const [],
      const IbkrAccountValue(value: 285164.50, currency: 'USD'),
      netLiquidationUsd: 285164.50,
    );
    final now = DateTime.now();
    final base = now.subtract(const Duration(days: 55));
    final start = base.subtract(Duration(days: base.weekday - DateTime.monday));
    var end = now.subtract(const Duration(days: 1));
    while (end.weekday == DateTime.saturday || end.weekday == DateTime.sunday) {
      end = end.subtract(const Duration(days: 1));
    }
    await accounts.cacheIbkrPerformance(
      'Default',
      IbkrPerformanceSeries(
        period: '1Y',
        measure: 'TWR',
        currency: 'USD',
        startDate: start,
        startNav: 289772.31,
        dates: [start.add(const Duration(days: 1)), end],
        nav: const [289772.31, 285164.50],
        cashFlows: const [0, 0],
        returnDates: [start, end],
        returns: const [0, 0],
      ),
    );
    final settings = SettingsState(localCurrencyDetector: () async => 'USD');
    await settings.initialized;
    addTearDown(settings.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ChartsPage(
              isActive: true,
              ibkrLoader: (_) async => throw StateError('offline'),
              ibkrPerformanceLoader: (_, __) async =>
                  throw StateError('offline'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final accountRow = find.byKey(const Key('chart-account-selector-Default'));
    final pct = tester.widget<Text>(
      find.descendant(of: accountRow, matching: find.text('-1.59%')),
    );
    final dollar = tester.widget<Text>(
      find.descendant(
        of: accountRow,
        matching: find.textContaining('4,607.81'),
      ),
    );
    expect(pct.style?.color, const Color(0xFFB3261E));
    expect(dollar.data, contains('-'));
    expect(dollar.style?.color, const Color(0xFFB3261E));
    expect(find.text('0.00%'), findsNothing);
    expect(find.byKey(const Key('portfolio-summary-content')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('IBKR portfolio summary aligns percent and dollar P/L', (
    WidgetTester tester,
  ) async {
    await seedTestSqlite({
      'ibkrAccountConfigs':
          '{"Default":{"enabled":true,"baseUrl":"https://ibkr.example.test","token":"secret-token"}}',
      'ibkrHistorySeeded:https://ibkr.example.test:Default:VOO': true,
      'chartPeriodYears': 0,
      'chartPeriodMonths': 1,
      'chartPeriodDays': 0,
    });
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(879, 1000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final accounts = testAccountManager();
    await accounts.init();
    final cachedPosition = Position(
      symbol: 'VOO',
      name: 'VANGUARD S&P 500 ETF',
      nativeCurrency: 'USD',
      netShares: 10,
      avgCost: 500,
      currentPrice: 550,
      firstBuyDate: DateTime(2025),
      lastBuyDate: DateTime(2026),
    );
    await accounts.cachePortfolio(
      'Default',
      [cachedPosition],
      const IbkrAccountValue(value: 333989.91, currency: 'NZD'),
      netLiquidationUsd: 196500,
    );
    final now = DateTime.now();
    await seedTestCandle(
      'VOO',
      DateTime(now.year, now.month, now.day),
      550,
    );

    var performanceLoads = 0;
    Future<IbkrPerformanceSeries> performanceLoader(
      IbkrAccountConfig _,
      String period,
    ) async {
      performanceLoads++;
      expect(period, '1Y');
      return IbkrPerformanceSeries(
        period: period,
        measure: 'TWR',
        currency: 'NZD',
        startDate: DateTime(2026, 8, 17),
        startNav: 300000,
        dates: [DateTime(2026, 8, 18), DateTime(2026, 9, 16)],
        nav: const [300000, 340000],
        cashFlows: const [0, 100000],
        returnDates: [DateTime(2026, 8, 18), DateTime(2026, 9, 16)],
        returns: const [0, 0.0549],
      );
    }

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SettingsState(
              localCurrencyDetector: () async => 'USD',
            ),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ChartsPage(
              ibkrLoader: (_) async => throw StateError('cache should be used'),
              ibkrPerformanceLoader: performanceLoader,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final pageList = tester
        .widgetList<ListView>(find.byType(ListView))
        .singleWhere((listView) => listView.scrollDirection == Axis.vertical);
    final pagePadding = pageList.padding! as EdgeInsets;
    expect(pagePadding.left, 0);
    expect(pagePadding.right, 0);
    final summaryPadding = tester.widget<Padding>(
      find.byKey(const Key('portfolio-summary-content')),
    );
    final summaryInsets = summaryPadding.padding as EdgeInsets;
    expect(summaryInsets.left, 32);
    expect(summaryInsets.right, 32);
    expect(performanceLoads, greaterThan(0));
    expect(
      find.descendant(
        of: find.byKey(const Key('chart-account-selector-Default')),
        matching: find.text('-15.00%'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('TWR'), findsNothing);
    expect(find.textContaining('return excl. transfers'), findsNothing);
    expect(find.textContaining('holdings change'), findsNothing);
    expect(find.byIcon(Icons.arrow_upward), findsNothing);
    expect(find.byIcon(Icons.arrow_downward), findsNothing);
    expect(find.textContaining('value change'), findsNothing);
    expect(tester.takeException(), null);

    await tester.tap(find.text('1y'));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byKey(const Key('chart-account-selector-Default')),
        matching: find.text('-15.00%'),
      ),
      findsOneWidget,
    );
    expect(find.text('History unavailable'), findsNothing);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('chart-account-selector-Default')),
        matching: find.text('-15.00%'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('exact ticker fallback is available while search is loading', (
    WidgetTester tester,
  ) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SettingsState(
              localCurrencyDetector: () async => 'USD',
            ),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();

    final search = find.descendant(
      of: find.byType(SearchBar),
      matching: find.byType(EditableText),
    );
    await tester.enterText(search, 'GLD');
    await tester.pump();

    expect(find.text('Use "GLD" anyway'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pump();
    expect(find.text('Use "GLD" anyway'), findsNothing);
  });

  testWidgets('empty ticker fallback stays hidden before typing', (
    WidgetTester tester,
  ) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SettingsState(
              localCurrencyDetector: () async => 'USD',
            ),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(SearchBar));
    await tester.pump();

    expect(find.text('Use "" anyway'), findsNothing);
  });

  test('chart axis percentages compact values from one thousand', () {
    expect(fmtChartAxisPercent(999), '+999%');
    expect(fmtChartAxisPercent(8), '+8%');
    expect(fmtChartAxisPercent(8.5), '+8.5%');
    expect(fmtChartAxisPercent(1000), '+1K%');
    expect(fmtChartAxisPercent(35000), '+35K%');
    expect(fmtChartAxisPercent(350000), '+350K%');
    expect(fmtChartAxisPercent(-350000), '-350K%');
  });

  testWidgets('desktop charts expose a manual refresh button', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SettingsState(
              localCurrencyDetector: () async => 'USD',
            ),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MaterialApp(home: Scaffold(body: ChartsPage())),
      ),
    );
    await tester.pump();
    await tester.pump();

    final refresh = find.byTooltip('Refresh');
    expect(refresh, findsOneWidget);
    expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
    expect(
      find.descendant(
        of: refresh,
        matching: find.byType(MarketChartLoading),
      ),
      findsNothing,
    );
    expect(tester.takeException(), null);
  });

  testWidgets('desktop chart search fills available width', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SettingsState(
              localCurrencyDetector: () async => 'USD',
            ),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();
    await tester.pump();

    final searchRect =
        tester.getRect(find.byKey(const Key('chart-search-bar')));
    expect(searchRect.width, greaterThan(1000));
    expect(searchRect.right, closeTo(1368, 1));
    expect(
      find.ancestor(
        of: find.byKey(const Key('chart-period-5d')),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<SingleChildScrollView>(
            find.ancestor(
              of: find.byKey(const Key('chart-period-5d')),
              matching: find.byType(SingleChildScrollView),
            ),
          )
          .scrollDirection,
      Axis.horizontal,
    );
    expect(find.byKey(const Key('chart-period-10y')), findsOneWidget);
    expect(tester.takeException(), null);
  });

  testWidgets('returning to Charts retains selected favorite chart stream',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(440, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({
      'chartPeriodYears': 0,
      'chartPeriodMonths': 2,
      'chartPeriodDays': 0,
      'favoriteStocks': ['SPY'],
    });
    await upsertSymbolCurrencyMetadata('SPY', 'USD', source: 'test');
    cacheSymbolMeta('SPY', 'USD');
    final now = DateTime.now();
    await seedTestCandle('SPY', now.subtract(const Duration(days: 24)), 100);
    await seedTestCandle('SPY', now.subtract(const Duration(days: 1)), 110);
    final accounts = testAccountManager();
    await accounts.init();
    final settings = SettingsState(localCurrencyDetector: () async => 'USD');
    addTearDown(settings.dispose);

    Widget page(bool active) => MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ChartsPage(
                key: const ValueKey('favorite-charts'),
                isActive: active,
                favoriteHistoryPrefetcher: (_, __) async {},
              ),
            ),
          ),
        );

    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SPY').first);
    await tester.pumpAndSettle();
    expect(find.byType(MarketLineChart), findsOneWidget);
    expect(find.byType(MarketChartLoading), findsNothing);

    await tester.pumpWidget(page(false));
    await tester.pump();
    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(find.byType(MarketLineChart), findsOneWidget);
    expect(find.byType(MarketChartLoading), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('returning to Charts preserves loaded SPY without a spinner',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(440, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({
      'chartPeriodYears': 0,
      'chartPeriodMonths': 2,
      'chartPeriodDays': 0,
    });
    await upsertSymbolCurrencyMetadata('SPY', 'USD', source: 'test');
    cacheSymbolMeta('SPY', 'USD');
    final now = DateTime.now();
    await seedTestCandle('SPY', now.subtract(const Duration(days: 28)), 100);
    await seedTestCandle('SPY', now.subtract(const Duration(days: 1)), 110);
    final accounts = testAccountManager();
    await accounts.init();
    final settings = SettingsState(localCurrencyDetector: () async => 'USD');
    addTearDown(settings.dispose);
    var stockLoads = 0;

    Widget page(bool active) => MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ChartsPage(
                key: const ValueKey('persistent-charts'),
                initialSymbol: 'SPY',
                isActive: active,
                stockCandleSyncer: (_, __, ___) async {
                  stockLoads++;
                },
              ),
            ),
          ),
        );

    await tester.pumpWidget(page(true));
    await tester.pumpAndSettle();
    expect(stockLoads, 1);
    expect(find.byType(MarketLineChart), findsOneWidget);
    expect(find.byType(MarketChartLoading), findsNothing);

    await tester.pumpWidget(page(false));
    await tester.pump();
    await tester.pumpWidget(page(true));
    await tester.pump();
    expect(find.byType(MarketLineChart), findsOneWidget);
    expect(find.byType(MarketChartLoading), findsNothing);
    expect(
      stockLoads,
      1,
      reason: 'Tab re-entry must not refetch an already loaded stock',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('SPY 2m refresh keeps cached chart and avoids portfolio requests',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({
      'chartPeriodYears': 0,
      'chartPeriodMonths': 2,
      'chartPeriodDays': 0,
    });
    await upsertSymbolCurrencyMetadata('SPY', 'USD', source: 'test');
    cacheSymbolMeta('SPY', 'USD');
    final today = DateTime.now();
    await seedTestCandle(
      'SPY',
      today.subtract(const Duration(days: 34)),
      100,
    );
    await seedTestCandle(
      'SPY',
      today.subtract(const Duration(days: 2)),
      105,
    );
    final accounts = testAccountManager();
    await accounts.init();
    final pendingRefresh = Completer<void>();
    var refreshCount = 0;
    var nonRefreshCount = 0;
    var brokerCount = 0;
    addTearDown(() {
      if (!pendingRefresh.isCompleted) pendingRefresh.complete();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) =>
                SettingsState(localCurrencyDetector: () async => 'USD'),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ChartsPage(
              initialSymbol: 'SPY',
              stockCandleSyncer: (symbol, requiredFrom, forceRefresh) {
                expect(symbol, 'SPY');
                expect(
                  requiredFrom.isAfter(
                    today.subtract(const Duration(days: 70)),
                  ),
                  isTrue,
                );
                if (!forceRefresh) {
                  nonRefreshCount++;
                  return Future<void>.value();
                }
                refreshCount++;
                return pendingRefresh.future;
              },
              ibkrLoader: (_) async {
                brokerCount++;
                throw StateError('Stock refresh fetched portfolio');
              },
              ibkrPerformanceLoader: (_, __) async {
                brokerCount++;
                throw StateError('Stock refresh fetched performance');
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(nonRefreshCount, 1);
    expect(find.byType(MarketLineChart), findsOneWidget);
    final before = tester.widget<MarketLineChart>(find.byType(MarketLineChart));
    expect(before.series.single.points, hasLength(2));

    await tester.tap(find.byTooltip('Refresh'));
    await tester.pump();
    expect(refreshCount, 1);
    expect(brokerCount, 0);
    expect(
      find.byType(MarketLineChart),
      findsOneWidget,
      reason: 'Cached SPY chart must remain visible during refresh',
    );
    expect(find.byType(MarketChartLoading), findsNothing);

    // Provider never answers: the visual loading state must still end.
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(find.byType(MarketLineChart), findsOneWidget);
    expect(find.byType(MarketChartLoading), findsNothing);
    expect(refreshCount, 1);
    expect(brokerCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('manual refresh reloads every configured IBKR account',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('IBKR Bot');
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://default.example.test',
        token: 'default-token',
      ),
    );
    await accounts.setIbkrConfig(
      'IBKR Bot',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://bot.example.test',
        token: 'bot-token',
      ),
    );

    final portfolioLoads = <String, int>{};
    final performanceLoads = <String, int>{};

    Future<IbkrPortfolioSnapshot> portfolioLoader(
      IbkrAccountConfig config,
    ) async {
      portfolioLoads.update(
        config.baseUrl,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
      final value = config.baseUrl.contains('bot') ? 25000.0 : 350000.0;
      return IbkrPortfolioSnapshot(
        account: config.baseUrl,
        positions: const [],
        summary: {
          'netliquidation': {'value': value, 'currency': 'USD'},
          'netliquidationbycurrency:usd': {
            'value': value,
            'currency': 'USD',
          },
        },
        ledger: const {},
      );
    }

    Future<IbkrPerformanceSeries> performanceLoader(
      IbkrAccountConfig config,
      String period,
    ) async {
      performanceLoads.update(
        config.baseUrl,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
      final start = config.baseUrl.contains('bot') ? 24000.0 : 340000.0;
      return IbkrPerformanceSeries(
        period: period,
        measure: 'TWR',
        currency: 'USD',
        startDate: DateTime(2026, 10, 1),
        startNav: start,
        dates: [DateTime(2026, 10, 2)],
        nav: [start + 1000],
        returnDates: [DateTime(2026, 10, 1), DateTime(2026, 10, 2)],
        returns: const [0, 0.01],
      );
    }

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SettingsState(
              localCurrencyDetector: () async => 'USD',
            ),
          ),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ChartsPage(
              ibkrLoader: portfolioLoader,
              ibkrPerformanceLoader: performanceLoader,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(portfolioLoads['https://default.example.test'], 1);
    expect(portfolioLoads['https://bot.example.test'], 1);
    expect(performanceLoads['https://default.example.test'], 1);
    expect(performanceLoads['https://bot.example.test'], 1);

    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();

    expect(portfolioLoads['https://default.example.test'], 2);
    expect(portfolioLoads['https://bot.example.test'], 2);
    expect(performanceLoads['https://default.example.test'], 2);
    expect(performanceLoads['https://bot.example.test'], 2);
  });

  testWidgets(
    'cached chart refresh releases gesture while performance is pending',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await seedTestSqlite({});

      final accounts = testAccountManager();
      await accounts.init();
      await accounts.setIbkrConfig(
        'Default',
        const IbkrAccountConfig(
          enabled: true,
          baseUrl: 'https://ibkr.example.test',
          token: 'secret-token',
        ),
      );
      await accounts.cachePortfolio(
        'Default',
        const [],
        const IbkrAccountValue(value: 5500, currency: 'USD'),
        netLiquidationUsd: 5500,
      );
      await accounts.cacheIbkrPerformance(
        'Default',
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'USD',
          startDate: DateTime(2026, 10, 1),
          startNav: 5000,
          dates: [DateTime(2026, 10, 5)],
          nav: const [5500],
          returnDates: [DateTime(2026, 10, 1), DateTime(2026, 10, 5)],
          returns: const [0, 0.1],
        ),
      );

      final pendingPerformance = Completer<IbkrPerformanceSeries>();
      var performanceLoads = 0;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsState()),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: ChartsPage(
                ibkrLoader: (_) async => IbkrPortfolioSnapshot(
                  account: '*****6552',
                  positions: const [],
                  summary: const {
                    'netliquidation': {
                      'value': 5500.0,
                      'currency': 'USD',
                    },
                  },
                  ledger: const {},
                ),
                ibkrPerformanceLoader: (_, __) {
                  performanceLoads++;
                  return pendingPerformance.future;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(performanceLoads, 0);

      final refresh = find.byTooltip('Refresh');
      expect(refresh, findsOneWidget);
      await tester.tap(refresh);
      await tester.pump();
      await tester.pump();

      expect(performanceLoads, 1);
      final refreshButton = tester.widget<IconButton>(
        find.ancestor(of: refresh, matching: find.byType(IconButton)),
      );
      expect(refreshButton.onPressed, isNull);
      expect(find.byType(MarketLineChart), findsOneWidget);

      // A pull returns immediately even while IBKR is unresolved, because a
      // fully rendered cached chart remains available. Repeated pulls must
      // not fan out into duplicate broker requests.
      await tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh()
          .timeout(const Duration(milliseconds: 500));
      await tester.pump();
      expect(performanceLoads, 1);
      expect(find.byType(MarketLineChart), findsOneWidget);
      expect(find.byType(MarketChartLoading), findsNothing);
      final stillUpdating = tester.widget<IconButton>(
        find.ancestor(of: refresh, matching: find.byType(IconButton)),
      );
      expect(
        stillUpdating.onPressed,
        isNull,
        reason: 'The broker refresh is still in flight',
      );

      pendingPerformance.complete(
        IbkrPerformanceSeries(
          period: '1Y',
          measure: 'TWR',
          currency: 'USD',
          startDate: DateTime(2026, 10, 1),
          startNav: 5000,
          dates: [DateTime(2026, 10, 6)],
          nav: const [5550],
          returnDates: [DateTime(2026, 10, 1), DateTime(2026, 10, 6)],
          returns: const [0, 0.11],
        ),
      );
      await tester.pumpAndSettle();
      final refreshAfterCompletion = tester.widget<IconButton>(
        find.ancestor(of: refresh, matching: find.byType(IconButton)),
      );
      expect(refreshAfterCompletion.onPressed, isNotNull);
    },
  );

  testWidgets('IBKR chart keeps cached account when forced refresh fails',
      (tester) async {
    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'secret-token',
      ),
    );
    await accounts.cachePortfolio(
      'Default',
      [
        Position(
          symbol: 'VOO',
          name: 'VANGUARD S&P 500 ETF',
          nativeCurrency: 'USD',
          netShares: 10,
          avgCost: 500,
          currentPrice: 550,
          firstBuyDate: DateTime(2025),
          lastBuyDate: DateTime(2026),
        ),
      ],
      const IbkrAccountValue(value: 5500, currency: 'USD'),
      netLiquidationUsd: 5500,
    );
    await accounts.cacheIbkrPerformance(
      'Default',
      IbkrPerformanceSeries(
        period: '1Y',
        measure: 'TWR',
        currency: 'USD',
        startDate: DateTime(2025, 10, 1),
        startNav: 5000,
        dates: [DateTime(2026, 9, 1), DateTime(2026, 10, 1)],
        nav: const [5250, 5500],
        returnDates: [DateTime(2025, 10, 1), DateTime(2026, 10, 1)],
        returns: const [0, 0.10],
      ),
    );

    var portfolioLoads = 0;
    var performanceLoads = 0;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ChartsPage(
              ibkrLoader: (_) async {
                portfolioLoads++;
                throw StateError('backend offline');
              },
              ibkrPerformanceLoader: (_, __) async {
                performanceLoads++;
                throw StateError('backend offline');
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(MarketLineChart), findsOneWidget);
    expect(find.text('Default'), findsOneWidget);

    accounts.requestIbkrRefresh();
    await tester.pumpAndSettle();

    expect(portfolioLoads, 1);
    expect(performanceLoads, 1);
    expect(find.byType(MarketLineChart), findsOneWidget);
    expect(find.text('Default'), findsOneWidget);
  });
}
