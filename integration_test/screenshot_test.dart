import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:market_monk/accounts_page.dart';
import 'package:market_monk/accounts/account_manager.dart';
import 'package:market_monk/charts/chart_widgets.dart';

import 'package:drift/drift.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:market_monk/charts_page.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/edit_ticker_page.dart';
import 'package:market_monk/holdings_page.dart';
import 'package:market_monk/main.dart' as app;
import 'package:market_monk/manual_cash.dart';
import 'package:market_monk/market_line_chart.dart';
import 'package:market_monk/market_data_store.dart';
import 'package:market_monk/portfolio_page.dart';
import 'package:market_monk/settings_page.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/trade_history_page.dart';
import 'package:market_monk/utils.dart';
import 'package:provider/provider.dart';

import '../test/sqlite_test_support.dart';

final DateTime _mockToday = canonicalMarketDay(DateTime.now());

const _assets = <(String, String, double, double, double)>[
  ('VOO', 'Vanguard S&P 500 ETF', 420, 540, 42),
  ('NVDA', 'NVIDIA Corporation', 91, 148, 60),
  ('MSFT', 'Microsoft Corporation', 412, 478, 18),
  ('AAPL', 'Apple Inc.', 225, 213, 25),
  ('AMZN', 'Amazon.com Inc.', 168, 206, 30),
  ('VXUS', 'Vanguard Total International Stock ETF', 58, 69, 90),
  ('TSLA', 'Tesla Inc.', 280, 254, 12),
];

// Synthetic, reproducible price paths: a shared market factor and independent
// asset moves. Bridge the random walks to the fixture's specified end prices
// so the displayed current holdings stay consistent across screenshots.
final _marketWalk = _randomWalk(4107);
final _assetWalks = [
  for (var a = 0; a < _assets.length; a++) _randomWalk(5309 + a * 137),
];

List<double> _randomWalk(int seed) {
  final random = math.Random(seed);
  final values = <double>[0];
  for (var day = 1; day <= 420; day++) {
    final shock = (random.nextDouble() + random.nextDouble() - 1) *
        (random.nextDouble() < 0.045 ? 3 : 1);
    values.add(values.last + shock);
  }
  final end = values.last;
  return [
    for (var day = 0; day <= 420; day++) values[day] - end * day / 420,
  ];
}

double _price(int asset, int day) {
  final (_, _, start, end, _) = _assets[asset];
  final progress = day / 420;
  final market = _marketWalk[day] * 0.019;
  final individual =
      _assetWalks[asset][day] * (asset == 1 || asset == 6 ? 0.032 : 0.018);
  return start *
      math.exp(math.log(end / start) * progress + market + individual);
}

List<CandlesCompanion> get mockCandles => [
      for (var a = 0; a < _assets.length; a++)
        for (var day = 0; day <= 420; day++)
          CandlesCompanion.insert(
            symbol: _assets[a].$1,
            date: _mockToday.subtract(Duration(days: 420 - day)),
            open: Value(_price(a, math.max(0, day - 1))),
            high: Value(
              math.max(_price(a, day), _price(a, math.max(0, day - 1))) * 1.007,
            ),
            low: Value(
              math.min(_price(a, day), _price(a, math.max(0, day - 1))) * 0.993,
            ),
            close: Value(_price(a, day)),
            adjClose: Value(_price(a, day)),
            volume: Value(1800000 + day * 1300),
            rawCurrency: const Value('USD'),
          ),
    ];

List<TradesCompanion> get mockTrades => [
      for (var a = 0; a < _assets.length; a++)
        for (var lot = 0; lot < 3; lot++)
          TradesCompanion.insert(
            profileId: 'profile-default',
            symbol: _assets[a].$1,
            name: _assets[a].$2,
            quantity: _assets[a].$5 / 3,
            price: _price(a, 45 + a * 7 + lot * 70),
            tradeType: 'open',
            tradeDate:
                _mockToday.subtract(Duration(days: 375 - a * 7 - lot * 70)),
            commission: const Value(1.25),
            rawCurrency: const Value('USD'),
            usdRateAtTrade: const Value(1),
          ),
      TradesCompanion.insert(
        profileId: 'profile-default',
        symbol: 'NVDA',
        name: 'NVIDIA Corporation',
        quantity: -8,
        price: 135.20,
        tradeType: 'close',
        tradeDate: _mockToday.subtract(const Duration(days: 48)),
        commission: const Value(1.25),
        realizedPL: const Value(230.40),
        rawCurrency: const Value('USD'),
        usdRateAtTrade: const Value(1),
      ),
    ];

String get _theme =>
    kIsWeb ? Uri.base.queryParameters['theme'] ?? 'dark' : 'dark';
bool get _full => kIsWeb && Uri.base.queryParameters['gallery'] == 'full';

enum TabBarState { chart, portfolio, holdings }

Future<void> _seedCash() async {
  for (final (label, rate, amount) in [
    ('Emergency fund', 4.5, 12500.0),
    ('Savings account', 3.8, 8200.0),
  ]) {
    final id = await testDatabase.into(testDatabase.manualCashHoldings).insert(
          ManualCashHoldingsCompanion.insert(
            profileId: 'profile-default',
            currency: 'USD',
            label: Value(label),
            interestRate: Value(rate),
          ),
        );
    await testDatabase.into(testDatabase.manualCashAdjustments).insert(
          ManualCashAdjustmentsCompanion.insert(
            holdingId: id,
            day: cashDay(_mockToday.subtract(const Duration(days: 90))),
            amount: amount,
            isInterest: false,
          ),
        );
  }
}

Future<void> appWrapper(WidgetTester tester, {bool cash = false}) async {
  WidgetsFlutterBinding.ensureInitialized();
  await seedTestSqlite({
    'theme': _theme == 'light' ? 'ThemeMode.light' : 'ThemeMode.dark',
    'pureBlack': _theme == 'amoled',
    'favoriteStocks': ['NVDA', 'VOO', 'MSFT'],
    'favoriteName:NVDA': 'NVIDIA Corporation',
    'favoriteName:VOO': 'Vanguard S&P 500 ETF',
    'favoriteName:MSFT': 'Microsoft Corporation',
    'systemColors': false,
    'curveLines': false,
    'displayCurrency': 'USD',
    'visibleCurrencies': ['USD'],
  });
  for (final (symbol, _, _, _, _) in _assets) {
    await upsertSymbolCurrencyMetadata(symbol, 'USD');
  }
  allRatesFromUsd['USD'] = 1.0;
  await testDatabase.candles.insertAll(mockCandles);
  await testDatabase.trades.insertAll(mockTrades);
  if (cash) await _seedCash();

  final settings = SettingsState(localCurrencyDetector: () async => 'USD');
  await settings.initialized;
  final accounts = testAccountManager();
  await accounts.init();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    accounts.dispose();
    settings.dispose();
  });
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: accounts),
      ],
      child: const app.MyApp(),
    ),
  );
}

BuildContext getBuildContext(WidgetTester tester, TabBarState? tabBarState) {
  switch (tabBarState) {
    case TabBarState.chart:
      return (tester.state(find.byType(ChartsPage)) as ChartsPageState).context;
    case TabBarState.portfolio:
      return (tester.state(
        find.byType(PortfolioPage),
      ) as PortfolioPageState)
          .context;
    case null:
      break;
    case TabBarState.holdings:
      return (tester.state(
        find.byType(HoldingsPage),
      ) as HoldingsPageState)
          .context;
  }

  return tester.element(find.byType(PageView));
}

void navigateTo({required BuildContext context, required Widget page}) {
  unawaited(
    Navigator.of(context).push(MaterialPageRoute(builder: (context) => page)),
  );
}

Future<void> generateScreenshot({
  required IntegrationTestWidgetsFlutterBinding binding,
  required WidgetTester tester,
  required String screenshotName,
  required TabBarState tabBarState,
  Future<void> Function(BuildContext context)? navigateToPage,
  Future<void> Function(WidgetTester)? interact,
  bool cash = false,
}) async {
  final requests = <Uri>[];
  final client = MockClient((request) async {
    requests.add(request.url);
    return http.Response('Screenshot fixtures must not need the network', 500);
  });
  addTearDown(() {
    client.close();
    expect(requests, isEmpty, reason: 'Screenshots must use only seeded data.');
  });
  await http.runWithClient(
    () async {
      await appWrapper(tester, cash: cash);
      final chartFinder = find.byType(MarketLineChart);
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!chartFinder.evaluate().any(
            (element) => (element.widget as MarketLineChart).series.any(
                  (line) => line.points.length > 1,
                ),
          )) {
        if (DateTime.now().isAfter(deadline)) {
          fail('The seeded portfolio chart did not finish loading.');
        }
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();

      final tabKey = switch (tabBarState) {
        TabBarState.chart => 'ChartPage',
        TabBarState.portfolio => 'PortfolioPage',
        TabBarState.holdings => 'HoldingsPage',
      };
      final desktopTab = find.byKey(Key('desktop-$tabKey'));
      final tab = desktopTab.evaluate().isNotEmpty
          ? desktopTab
          : find.byKey(Key(tabKey));
      expect(tab, findsOneWidget);
      await tester.tap(tab);
      await tester.pumpAndSettle();

      if (navigateToPage != null) {
        final navState = getBuildContext(tester, tabBarState);
        if (!navState.mounted) return;
        await navigateToPage(navState);
      }

      await tester.pumpAndSettle();

      if (interact != null) await interact(tester);

      if (tabBarState == TabBarState.chart &&
          navigateToPage == null &&
          interact == null) {
        final chartFinder = find.byType(MarketLineChart);
        expect(chartFinder, findsWidgets);
        final chart = tester.widget<MarketLineChart>(chartFinder.first);
        expect(
          chart.series.any((line) => line.points.length > 1),
          isTrue,
          reason:
              'The README chart screenshot must contain a visible data series.',
        );
      }

      for (final chart in tester.widgetList<MarketLineChart>(
        find.byType(MarketLineChart),
      )) {
        expect(
          chart.curveLines,
          isFalse,
          reason: 'Screenshot charts must use straight segments.',
        );
      }

      if (!kIsWeb) await binding.convertFlutterSurfaceToImage();
      await tester.pumpAndSettle();
      await binding.takeScreenshot(screenshotName);
    },
    () => client,
  );
}

Future<void> _history(BuildContext context) async {
  final rows =
      mockTrades.where((trade) => trade.symbol.value == 'NVDA').toList();
  navigateTo(
    context: context,
    page: TradeHistoryPage(
      summary: SymbolSummary(
        symbol: 'NVDA',
        name: 'NVIDIA Corporation',
        position: Position(
          symbol: 'NVDA',
          name: 'NVIDIA Corporation',
          nativeCurrency: 'USD',
          netShares: 52,
          avgCost: rows
                  .take(3)
                  .map((row) => row.price.value)
                  .reduce((a, b) => a + b) /
              3,
          currentPrice: 148,
          firstBuyDate: rows.first.tradeDate.value,
          lastBuyDate: rows[2].tradeDate.value,
        ),
        trades: [
          for (var i = 0; i < rows.length; i++)
            Trade(
              id: i + 1,
              symbol: 'NVDA',
              name: 'NVIDIA Corporation',
              quantity: rows[i].quantity.value,
              price: rows[i].price.value,
              tradeType: rows[i].tradeType.value,
              tradeDate: rows[i].tradeDate.value,
              realizedPL:
                  rows[i].realizedPL.present ? rows[i].realizedPL.value : 0,
              commission: 1.25,
              rawCurrency: 'USD',
            ),
        ],
      ),
    ),
  );
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  void shot(
    String name,
    TabBarState tab, {
    Future<void> Function(BuildContext)? page,
    Future<void> Function(WidgetTester)? interact,
    bool cash = false,
  }) {
    testWidgets(
      name,
      (tester) => generateScreenshot(
        binding: binding,
        tester: tester,
        screenshotName: name,
        tabBarState: tab,
        navigateToPage: page,
        interact: interact,
        cash: cash,
      ),
    );
  }

  final chart = TabBarState.chart;
  final portfolio = TabBarState.portfolio;
  final holdings = TabBarState.holdings;
  Future<void> settings(BuildContext c) async =>
      navigateTo(context: c, page: const SettingsPage());
  Future<void> accounts(BuildContext c) async =>
      navigateTo(context: c, page: const AccountsPage());
  Future<void> ticker(BuildContext c) async =>
      navigateTo(context: c, page: const EditTickerPage(symbol: 'NVDA'));
  Future<void> addTrade(BuildContext c) async =>
      navigateTo(context: c, page: const EditTickerPage());
  Future<void> tap(WidgetTester tester, String key) async {
    final target = find.byKey(Key(key));
    expect(target, findsOneWidget);
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> candles(WidgetTester tester) async {
    final context = getBuildContext(tester, chart);
    await context.read<SettingsState>().setShowCandlesticks(true);
    await tester.pumpAndSettle();
  }

  Future<void> fillTrade(WidgetTester tester) async {
    for (final (label, value) in [
      ('Amount', '12'),
      ('Price', '148.00'),
      ('Quote currency', 'USD'),
    ]) {
      final field = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.labelText == label ||
                (label == 'Quote currency' &&
                    (w.decoration?.labelText ?? '')
                        .startsWith('Original quote unit'))),
      );
      expect(field, findsOneWidget);
      tester.widget<TextField>(field).controller!.text = value;
      await tester.pump();
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
  }

  Future<void> chartSettings(WidgetTester tester) async {
    final field = tester.widget<TextField>(
      find.byKey(const Key('settings-search')),
    );
    field.controller!.text = 'Charts';
    field.onChanged!('Charts');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
  }

  Future<void> populatedAccounts(WidgetTester tester) async {
    final context = tester.element(find.byType(AccountsPage));
    final manager = context.read<AccountManager>();
    await manager.addAccount('Retirement');
    await manager.addAccount('Long-term investing');
    await tester.pumpAndSettle();
  }

  Future<void> pastAllocation(WidgetTester tester) async {
    final slider = find.byKey(const Key('portfolio-return-period'));
    expect(slider, findsOneWidget);
    final control = tester.widget<Slider>(slider);
    expect(control.max, greaterThan(1));
    control.onChanged!(control.max / 2);
    await tester.pumpAndSettle();
  }

  Future<void> rollingAverage(WidgetTester tester) async {
    final context = getBuildContext(tester, chart);
    await context.read<SettingsState>().setShowRollingAverage(true);
    await tester.pumpAndSettle();
  }

  Future<void> sellTrade(WidgetTester tester) async {
    await fillTrade(tester);
    await tester.tap(find.text('Sell'));
    await tester.pumpAndSettle();
  }

  Future<void> addCash(WidgetTester tester) async {
    await tap(tester, 'holdings-add');
    await tester.tap(find.text('Cash'));
    await tester.pumpAndSettle();
    for (final (label, value) in [
      ('Label (optional)', 'Emergency fund'),
      ('Annual rate (optional)', '4.5'),
      ('Opening balance', '12500'),
    ]) {
      tester
          .widget<TextField>(find.widgetWithText(TextField, label))
          .controller!
          .text = value;
      await tester.pump();
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
  }

  Future<void> manageCash(WidgetTester tester) async {
    await tester.tap(find.text('Emergency fund'));
    await tester.pumpAndSettle();
    tester
        .widget<TextField>(find.widgetWithText(TextField, 'Amount'))
        .controller!
        .text = '500';
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
  }

  Future<void> favorite(WidgetTester tester) async {
    final symbol = find
        .byWidgetPredicate((w) => w is FavoriteChartCard && w.symbol == 'NVDA')
        .hitTestable();
    expect(symbol, findsWidgets);
    await tester.tap(symbol.first);
    await tester.pumpAndSettle();
  }

  if (!_full) {
    shot('1_en-US', chart);
    shot('2_en-US', portfolio);
    shot('3_en-US', holdings);
    shot('4_en-US', holdings, page: _history);
    shot('5_en-US', chart, interact: favorite);
    shot('6_en-US', portfolio, page: ticker, interact: fillTrade);
    shot('7_en-US', portfolio, page: settings);
    shot('8_en-US', chart, interact: candles);
    return;
  }
  shot('full-chart', chart);
  shot('full-portfolio', portfolio);
  shot('full-holdings', holdings);
  shot('full-trade-history', holdings, page: _history);
  shot('full-benchmark-comparison', chart, interact: favorite);
  shot('full-buy-trade', portfolio, page: ticker, interact: fillTrade);
  shot('full-settings', portfolio, page: settings);
  shot('full-candlesticks', chart, interact: candles);
  shot('full-accounts', portfolio, page: accounts, interact: populatedAccounts);
  shot('full-add-trade', holdings, page: addTrade);
  shot('full-add-cash', holdings, interact: addCash);
  shot('full-cash-holdings', holdings, cash: true);
  shot('full-manage-cash', holdings, interact: manageCash, cash: true);
  shot('full-sell-trade', holdings, page: ticker, interact: sellTrade);
  shot('full-historical-allocation', portfolio, interact: pastAllocation);
  shot(
    'full-chart-settings',
    portfolio,
    page: settings,
    interact: chartSettings,
  );
  shot('full-rolling-average', chart, interact: rollingAverage);
  shot(
    'full-chart-one-month',
    chart,
    interact: (t) => tap(t, 'chart-period-1m'),
  );
  shot(
    'full-chart-six-months',
    chart,
    interact: (t) => tap(t, 'chart-period-6m'),
  );
}
