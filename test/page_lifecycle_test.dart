import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/background_network_coordinator.dart';
import 'package:market_monk/charts_page.dart';
import 'package:market_monk/market_chart_loading.dart';
import 'package:market_monk/market_line_chart.dart';
import 'package:market_monk/holdings_page.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/main.dart';
import 'package:market_monk/portfolio_page.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/utils.dart';
import 'package:provider/provider.dart';

import 'sqlite_test_support.dart';

IbkrPortfolioSnapshot _snapshot(String account) => IbkrPortfolioSnapshot(
      account: account,
      positions: [
        const IbkrPosition(
          symbol: 'VOO',
          securityType: 'STK',
          currency: 'USD',
          exchange: 'NASDAQ',
          conid: 1,
          quantity: 1,
          marketPrice: 100,
          marketValue: 100,
          averageCost: 90,
          unrealizedPnl: 10,
          realizedPnl: 0,
        ),
      ],
      summary: const {
        'netliquidation': {'value': 100.0, 'currency': 'USD'},
      },
      ledger: const {},
    );

IbkrPerformanceSeries _performance() => IbkrPerformanceSeries(
      period: '1Y',
      measure: 'TWR',
      currency: 'USD',
      startDate: DateTime(2025, 10, 3),
      startNav: 90,
      dates: [DateTime(2026, 10, 2)],
      nav: const [100],
      returnDates: [DateTime(2025, 10, 3), DateTime(2026, 10, 2)],
      returns: const [0, 0.1],
    );

Future<T> _observed<T>(String category, Future<T> Function() request) =>
    backgroundNetworkCoordinator.observe<T>(category, request);

Future<void> _disposeTestApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

Position _position() => Position(
      symbol: 'VOO',
      name: 'VANGUARD S&P 500 ETF',
      nativeCurrency: 'USD',
      netShares: 1,
      avgCost: 90,
      currentPrice: 100,
      firstBuyDate: DateTime(2025, 10, 3),
      lastBuyDate: DateTime(2026, 10, 2),
    );

Future<AccountManager> _configuredAccount() async {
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
  return accounts;
}

Widget _app(AccountManager accounts, Widget child) => MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => SettingsState()),
        ChangeNotifierProvider.value(value: accounts),
      ],
      child: MaterialApp(home: Scaffold(body: child)),
    );

class _LifecycleTabs extends StatefulWidget {
  final Future<IbkrPortfolioSnapshot> Function(IbkrAccountConfig)
      chartPortfolioLoader;
  final Future<IbkrPerformanceSeries> Function(IbkrAccountConfig, String)
      chartPerformanceLoader;
  final Future<IbkrPortfolioSnapshot> Function(IbkrAccountConfig)
      portfolioLoader;
  final Future<IbkrPerformanceSeries> Function(IbkrAccountConfig, String)
      portfolioPerformanceLoader;

  const _LifecycleTabs({
    required this.chartPortfolioLoader,
    required this.chartPerformanceLoader,
    required this.portfolioLoader,
    required this.portfolioPerformanceLoader,
  });

  @override
  State<_LifecycleTabs> createState() => _LifecycleTabsState();
}

class _LifecycleTabsState extends State<_LifecycleTabs> {
  final _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _select(int index) {
    setState(() => _index = index);
    _controller.jumpToPage(index);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            TextButton(
              key: const Key('charts-tab'),
              onPressed: () => _select(0),
              child: const Text('Charts'),
            ),
            TextButton(
              key: const Key('portfolio-tab'),
              onPressed: () => _select(1),
              child: const Text('Portfolio'),
            ),
          ],
        ),
        Expanded(
          child: PageView(
            controller: _controller,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              ChartsPage(
                key: const ValueKey('charts-page'),
                isActive: _index == 0,
                ibkrLoader: widget.chartPortfolioLoader,
                ibkrPerformanceLoader: widget.chartPerformanceLoader,
              ),
              PortfolioPage(
                key: const ValueKey('portfolio-page'),
                isActive: _index == 1,
                ibkrLoader: widget.portfolioLoader,
                ibkrPerformanceLoader: widget.portfolioPerformanceLoader,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(backgroundNetworkCoordinator.resetDiagnostics);

  testWidgets('Charts to Portfolio to Charts reuses loaded portfolio data',
      (tester) async {
    await seedTestSqlite({});
    final accounts = await _configuredAccount();
    var chartPortfolioLoads = 0;
    var chartPerformanceLoads = 0;
    await tester.pumpWidget(
      _app(
        accounts,
        _LifecycleTabs(
          chartPortfolioLoader: (_) async {
            chartPortfolioLoads++;
            return _snapshot('Default');
          },
          chartPerformanceLoader: (_, __) async {
            chartPerformanceLoads++;
            return _performance();
          },
          portfolioLoader: (_) async => _snapshot('Default'),
          portfolioPerformanceLoader: (_, __) async => _performance(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(chartPortfolioLoads, greaterThan(0));
    expect(chartPerformanceLoads, greaterThan(0));
    final initialPortfolioLoads = chartPortfolioLoads;
    final initialPerformanceLoads = chartPerformanceLoads;
    expect(find.byType(MarketLineChart), findsOneWidget);

    await tester.tap(find.byKey(const Key('portfolio-tab')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const Key('charts-tab')));
    await tester.pump();

    expect(chartPortfolioLoads, initialPortfolioLoads);
    expect(chartPerformanceLoads, initialPerformanceLoads);
    expect(find.byType(MarketChartLoading), findsNothing);
    expect(find.byType(MarketLineChart), findsOneWidget);
    await _disposeTestApp(tester);
  });

  testWidgets('tab switching does not let the hidden portfolio fetch', (
    tester,
  ) async {
    await seedTestSqlite({});

    final accounts = await _configuredAccount();
    var chartPortfolioLoads = 0;
    var portfolioLoads = 0;
    var portfolioPerformanceLoads = 0;

    await tester.pumpWidget(
      _app(
        accounts,
        _LifecycleTabs(
          chartPortfolioLoader: (_) async {
            chartPortfolioLoads++;
            throw StateError('chart load deliberately leaves cache empty');
          },
          chartPerformanceLoader: (_, __) async => _performance(),
          portfolioLoader: (_) =>
              _observed(RequestCategory.ibkrPortfolio, () async {
            portfolioLoads++;
            return _snapshot('Default');
          }),
          portfolioPerformanceLoader: (_, __) =>
              _observed(RequestCategory.ibkrPerformance, () async {
            portfolioPerformanceLoads++;
            return _performance();
          }),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(chartPortfolioLoads, greaterThan(0));
    expect(portfolioLoads, 0);
    expect(portfolioPerformanceLoads, 0);
    expect(
      backgroundNetworkCoordinator.startedCount(RequestCategory.ibkrPortfolio),
      0,
    );
    expect(
      backgroundNetworkCoordinator.startedCount(
        RequestCategory.ibkrPerformance,
      ),
      0,
    );
    final chartLoadsBeforeSwitch = chartPortfolioLoads;

    await tester.tap(find.byKey(const Key('portfolio-tab')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(portfolioLoads, 1);
    expect(portfolioPerformanceLoads, 1);
    expect(chartPortfolioLoads, chartLoadsBeforeSwitch);
    expect(
      backgroundNetworkCoordinator.startedCount(RequestCategory.ibkrPortfolio),
      1,
    );
    expect(
      backgroundNetworkCoordinator.startedCount(
        RequestCategory.ibkrPerformance,
      ),
      1,
    );
    await _disposeTestApp(tester);
  });

  testWidgets('inactive portfolio ignores app resume', (tester) async {
    await seedTestSqlite({});

    final accounts = await _configuredAccount();
    await accounts.cachePortfolio(
      'Default',
      [_position()],
      const IbkrAccountValue(value: 100, currency: 'USD'),
      netLiquidationUsd: 100,
    );
    await accounts.cacheIbkrPerformance('Default', _performance());
    var portfolioLoads = 0;
    var performanceLoads = 0;
    const key = ValueKey('portfolio-lifecycle');

    Widget page(bool isActive) => _app(
          accounts,
          PortfolioPage(
            key: key,
            isActive: isActive,
            ibkrLoader: (_) =>
                _observed(RequestCategory.ibkrPortfolio, () async {
              portfolioLoads++;
              return _snapshot('Default');
            }),
            ibkrPerformanceLoader: (_, __) =>
                _observed(RequestCategory.ibkrPerformance, () async {
              performanceLoads++;
              return _performance();
            }),
          ),
        );

    await tester.pumpWidget(page(false));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 50));

    expect(portfolioLoads, 0);
    expect(performanceLoads, 0);
    expect(
      backgroundNetworkCoordinator.startedCount(RequestCategory.ibkrPortfolio),
      0,
    );
    expect(
      backgroundNetworkCoordinator.startedCount(
        RequestCategory.ibkrPerformance,
      ),
      0,
    );

    await tester.pumpWidget(page(true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(portfolioLoads, 0);
    expect(performanceLoads, 0);

    await tester.pumpWidget(page(false));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 50));

    expect(portfolioLoads, 0);
    expect(performanceLoads, 0);
    expect(
      backgroundNetworkCoordinator.startedCount(RequestCategory.ibkrPortfolio),
      0,
    );
    expect(
      backgroundNetworkCoordinator.startedCount(
        RequestCategory.ibkrPerformance,
      ),
      0,
    );
    await _disposeTestApp(tester);
  });

  testWidgets('fresh portfolio launch records one request per IBKR category', (
    tester,
  ) async {
    await seedTestSqlite({});
    final accounts = await _configuredAccount();
    await tester.pumpWidget(
      _app(
        accounts,
        PortfolioPage(
          ibkrLoader: (_) => _observed(
            RequestCategory.ibkrPortfolio,
            () async => _snapshot('Default'),
          ),
          ibkrPerformanceLoader: (_, __) => _observed(
            RequestCategory.ibkrPerformance,
            () async => _performance(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      backgroundNetworkCoordinator.startedCount(RequestCategory.ibkrPortfolio),
      1,
    );
    expect(
      backgroundNetworkCoordinator.completedCount(
        RequestCategory.ibkrPortfolio,
      ),
      1,
    );
    expect(
      backgroundNetworkCoordinator.startedCount(
        RequestCategory.ibkrPerformance,
      ),
      1,
    );
    expect(
      backgroundNetworkCoordinator.completedCount(
        RequestCategory.ibkrPerformance,
      ),
      1,
    );
    await _disposeTestApp(tester);
  });

  testWidgets(
    'warm portfolio launch with fresh cache records no IBKR requests',
    (tester) async {
      await seedTestSqlite({});
      final accounts = await _configuredAccount();
      await accounts.cachePortfolio(
        'Default',
        [_position()],
        const IbkrAccountValue(value: 100, currency: 'USD'),
        netLiquidationUsd: 100,
      );
      await accounts.cacheIbkrPerformance('Default', _performance());

      await tester.pumpWidget(
        _app(
          accounts,
          PortfolioPage(
            ibkrLoader: (_) => _observed(
              RequestCategory.ibkrPortfolio,
              () async => throw StateError('fresh cache should be used'),
            ),
            ibkrPerformanceLoader: (_, __) => _observed(
              RequestCategory.ibkrPerformance,
              () async => throw StateError('fresh cache should be used'),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        backgroundNetworkCoordinator.startedCount(
          RequestCategory.ibkrPortfolio,
        ),
        0,
      );
      expect(
        backgroundNetworkCoordinator.startedCount(
          RequestCategory.ibkrPerformance,
        ),
        0,
      );
      await _disposeTestApp(tester);
    },
  );

  testWidgets('manual refresh records exactly one request per IBKR category', (
    tester,
  ) async {
    await seedTestSqlite({});
    final accounts = await _configuredAccount();
    await accounts.cachePortfolio(
      'Default',
      [_position()],
      const IbkrAccountValue(value: 100, currency: 'USD'),
      netLiquidationUsd: 100,
    );
    await accounts.cacheIbkrPerformance('Default', _performance());

    await tester.pumpWidget(
      _app(
        accounts,
        PortfolioPage(
          ibkrLoader: (_) => _observed(
            RequestCategory.ibkrPortfolio,
            () async => _snapshot('Default'),
          ),
          ibkrPerformanceLoader: (_, __) => _observed(
            RequestCategory.ibkrPerformance,
            () async => _performance(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      backgroundNetworkCoordinator.startedCount(RequestCategory.ibkrPortfolio),
      0,
    );

    accounts.requestIbkrRefresh();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      backgroundNetworkCoordinator.startedCount(RequestCategory.ibkrPortfolio),
      1,
    );
    expect(
      backgroundNetworkCoordinator.startedCount(
        RequestCategory.ibkrPerformance,
      ),
      1,
    );
    await _disposeTestApp(tester);
  });

  testWidgets(
    'account switch fetches only the newly active IBKR profile once',
    (tester) async {
      await seedTestSqlite({});
      final accounts = await _configuredAccount();
      await accounts.addAccount('Bot');
      await accounts.setIbkrConfig(
        'Bot',
        const IbkrAccountConfig(
          enabled: true,
          baseUrl: 'https://bot.example.test',
          token: 'secret-token',
        ),
      );
      await accounts.cachePortfolio(
        'Default',
        [_position()],
        const IbkrAccountValue(value: 100, currency: 'USD'),
        netLiquidationUsd: 100,
      );
      await accounts.cacheIbkrPerformance('Default', _performance());

      final loadedHosts = <String>[];
      await tester.pumpWidget(
        _app(
          accounts,
          PortfolioPage(
            ibkrLoader: (config) => _observed(
              RequestCategory.ibkrPortfolio,
              () async {
                loadedHosts.add(Uri.parse(config.baseUrl).host);
                return _snapshot('Bot');
              },
            ),
            ibkrPerformanceLoader: (_, __) => _observed(
              RequestCategory.ibkrPerformance,
              () async => _performance(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        backgroundNetworkCoordinator.startedCount(
          RequestCategory.ibkrPortfolio,
        ),
        0,
      );

      await accounts.switchAccount('Bot');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(accounts.activeAccount, 'Bot');
      expect(loadedHosts, ['bot.example.test']);
      expect(
        backgroundNetworkCoordinator.startedCount(
          RequestCategory.ibkrPortfolio,
        ),
        1,
      );
      expect(
        backgroundNetworkCoordinator.startedCount(
          RequestCategory.ibkrPerformance,
        ),
        1,
      );
      await _disposeTestApp(tester);
    },
  );

  testWidgets('holdings reactivation performs one preload', (tester) async {
    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();
    var positionLoads = 0;
    const key = ValueKey('holdings-lifecycle');

    Widget page(bool isActive) => _app(
          accounts,
          HoldingsPage(
            key: key,
            isActive: isActive,
            positionsLoader: (_) async {
              positionLoads++;
              return [_position()];
            },
          ),
        );

    await tester.pumpWidget(page(true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(positionLoads, 1);

    await tester.pumpWidget(page(false));
    await tester.pump(const Duration(milliseconds: 50));
    expect(positionLoads, 1);

    await tester.pumpWidget(page(true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(positionLoads, 2);
    await _disposeTestApp(tester);
  });

  testWidgets('deactivating charts stops follow-on broker requests', (
    tester,
  ) async {
    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Bot');
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://default.example.test',
        token: 'secret-token',
      ),
    );
    await accounts.setIbkrConfig(
      'Bot',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://bot.example.test',
        token: 'secret-token',
      ),
    );

    final firstLoad = Completer<IbkrPortfolioSnapshot>();
    var defaultLoads = 0;
    var botLoads = 0;
    const key = ValueKey('charts-lifecycle');

    Future<IbkrPortfolioSnapshot> loader(IbkrAccountConfig config) {
      if (config.baseUrl.contains('default')) {
        defaultLoads++;
        return firstLoad.future;
      }
      botLoads++;
      return Future.value(_snapshot('Bot'));
    }

    Widget page(bool isActive) => _app(
          accounts,
          ChartsPage(
            key: key,
            isActive: isActive,
            ibkrLoader: loader,
            ibkrPerformanceLoader: (_, __) async => _performance(),
          ),
        );

    await tester.pumpWidget(page(true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(defaultLoads, 1);
    expect(botLoads, 1, reason: 'Independent accounts load concurrently');

    await tester.pumpWidget(page(false));
    await tester.pump();
    firstLoad.complete(_snapshot('Default'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(defaultLoads, 1);
    expect(botLoads, 1, reason: 'Deactivation must not start another request');
    await _disposeTestApp(tester);
  });

  testWidgets('fresh chart startup stays within the IBKR request budget',
      (tester) async {
    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Bot');
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://default-startup.example.test',
        token: 'secret-token',
      ),
    );
    await accounts.setIbkrConfig(
      'Bot',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://bot-startup.example.test',
        token: 'secret-token',
      ),
    );

    var portfolioLoads = 0;
    var performanceLoads = 0;
    final expectedIbkrAccounts = accounts.accounts.length;
    final freshStartupRequestBudget = expectedIbkrAccounts * 2;

    await tester.pumpWidget(
      _app(
        accounts,
        ChartsPage(
          isActive: true,
          ibkrLoader: (config) async {
            portfolioLoads++;
            return _snapshot(
              config.baseUrl.contains('bot') ? 'Bot' : 'Default',
            );
          },
          ibkrPerformanceLoader: (_, __) async {
            performanceLoads++;
            return _performance();
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(portfolioLoads, expectedIbkrAccounts);
    expect(performanceLoads, expectedIbkrAccounts);
    expect(
      portfolioLoads + performanceLoads,
      lessThanOrEqualTo(freshStartupRequestBudget),
    );
    await _disposeTestApp(tester);
  });
}
