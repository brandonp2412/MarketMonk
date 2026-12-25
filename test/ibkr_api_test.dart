import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:market_monk/database.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/utils.dart';
import 'sqlite_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await seedTestSqlite({});
    allRatesFromUsd
      ..clear()
      ..['USD'] = 1.0;
  });

  test('IBKR refuses insecure remote HTTP before sending credentials',
      () async {
    var contactedNetwork = false;
    for (final insecureUrl in [
      'http://192.168.100.200:8091',
      'http://intranet.example.test:8091',
      'http://example.com',
    ]) {
      final client = IbkrApiClient(
        IbkrAccountConfig(
          enabled: true,
          baseUrl: insecureUrl,
          token: 'secret-token',
        ),
        get: (uri, {headers}) async {
          contactedNetwork = true;
          return http.Response('{}', 200);
        },
      );
      await expectLater(
        client.testConnection(),
        throwsA(isA<FormatException>()),
      );
    }
    expect(contactedNetwork, isFalse);
  });

  test('IBKR still permits loopback HTTP for local development', () async {
    Uri? requestedUri;
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'http://127.0.0.1:8091',
        token: 'development-token',
      ),
      get: (uri, {headers}) async {
        requestedUri = uri;
        return http.Response('{"status":"ok"}', 200);
      },
    );
    await client.testConnection();
    expect(requestedUri.toString(), 'http://127.0.0.1:8091/v1/health');
  });

  test(
      'portfolio observation date is provisional and broker dates take precedence',
      () {
    final provisional = IbkrPortfolioSnapshot.fromJson(const {
      'account': '****1234',
      'snapshot_date': '2026-10-12',
      'positions': <Object>[],
    });
    expect(provisional.asOfDate, DateTime(2026, 10, 12));
    final brokerDated = IbkrPortfolioSnapshot.fromJson(const {
      'account': '****1234',
      'snapshot_date': '2026-10-12',
      'as_of_date': '2026-10-09',
      'positions': <Object>[],
    });
    expect(brokerDated.asOfDate, DateTime(2026, 10, 9));
  });

  test('IBKR cash uses account summary before base ledger', () {
    final summary = IbkrPortfolioSnapshot.fromJson(const {
      'account': 'TEST',
      'summary': {
        'netliquidation': {'value': 1000, 'currency': 'NZD'},
        'totalcashvalue': {'amount': 270, 'currency': 'NZD'},
      },
      'ledger': {
        'BASE': {'cashbalance': 100},
      },
    });
    expect(
      summary.cashBalance,
      const IbkrAccountValue(value: 270, currency: 'NZD'),
    );
    final ledgerOnly = IbkrPortfolioSnapshot.fromJson(const {
      'account': 'TEST',
      'summary': {
        'netliquidation': {'value': 1000, 'currency': 'NZD'},
      },
      'ledger': {
        'BASE': {'cashbalance': 100},
      },
    });
    expect(
      ledgerOnly.cashBalance,
      const IbkrAccountValue(value: 100, currency: 'NZD'),
    );
    expect(
      IbkrPortfolioSnapshot.fromJson(const {
        'account': 'TEST',
        'summary': {},
        'ledger': {},
      }).cashBalance,
      isNull,
    );
  });

  test('IBKR client authenticates and parses portfolio snapshots', () async {
    Uri? requestedUri;
    Map<String, String>? requestedHeaders;
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test/base/',
        token: 'secret-token',
      ),
      get: (uri, {headers}) async {
        requestedUri = uri;
        requestedHeaders = headers;
        return http.Response(
          '''{"account":"****1234","read_only":true,"as_of_date":"2026-10-05","summary":{"netliquidation":{"value":324961.06,"currency":"NZD"},"netliquidationbycurrency":{"value":191853.54,"currency":"USD"}},"ledger":{},"positions":[{"symbol":"AAPL","security_type":"STK","currency":"USD","exchange":"NASDAQ","conid":265598,"quantity":10,"market_price":200,"market_value":2000,"average_cost":150,"unrealized_pnl":500,"realized_pnl":25}]}''',
          200,
        );
      },
    );

    final snapshot = await client.fetchPortfolio();

    expect(
      requestedUri.toString(),
      'https://ibkr.example.test/base/v1/portfolio',
    );
    expect(requestedHeaders?['Authorization'], 'Bearer secret-token');
    expect(snapshot.account, '****1234');
    expect(snapshot.asOfDate, DateTime(2026, 10, 5));
    expect(snapshot.positions, hasLength(1));
    expect(snapshot.positions.single.symbol, 'AAPL');
    expect(snapshot.positions.single.marketValue, 2000);
    expect(snapshot.netLiquidation?.value, 324961.06);
    expect(snapshot.netLiquidation?.currency, 'NZD');
    expect(snapshot.netLiquidationUsd?.value, 191853.54);
    expect(snapshot.netLiquidationUsd?.currency, 'USD');

    cacheIbkrAccountExchangeRate(snapshot);
    expect(
      allRatesFromUsd['NZD'],
      closeTo(324961.06 / 191853.54, 0.000001),
    );
  });

  test('IBKR client authenticates and parses historical candles', () async {
    Uri? requestedUri;
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test/base/',
        token: 'secret-token',
      ),
      // The shared pacer may belong to an earlier widget test's fake clock.
      historicalPacer: IbkrHistoricalPacer(spacing: Duration.zero),
      get: (uri, {headers}) async {
        requestedUri = uri;
        return http.Response(
          '''{"read_only":true,"source":"native","symbol":"AAPL","currency":"USD","candles":[{"date":"2026-08-28","open":198,"high":202,"low":197,"close":200,"volume":1234}]}''',
          200,
        );
      },
    );

    final history = await client.fetchHistoricalCandles('AAPL', years: 10);

    expect(
      requestedUri.toString(),
      'https://ibkr.example.test/base/v1/historical?symbol=AAPL&years=10',
    );
    expect(history.symbol, 'AAPL');
    expect(history.currency, 'USD');
    expect(history.candles, hasLength(1));
    expect(history.candles.single.date, DateTime(2026, 8, 28));
    expect(history.candles.single.close, 200);
    expect(history.candles.single.volume, 1234);
  });

  test('IBKR client parses broker NAV and TWR performance', () async {
    Uri? requestedUri;
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test/base/',
        token: 'secret-token',
      ),
      get: (uri, {headers}) async {
        requestedUri = uri;
        return http.Response(
          '''{"read_only":true,"source":"client_portal","period":"1M","measure":"TWR","currency":"NZD","start_date":"20260817","start_nav":336605.45,"dates":["20260818","20260916"],"nav":[335900.0,333989.91],"cash_flows":[0,10000],"return_dates":["20260818","20260916"],"returns":[-0.0021,0.0549]}''',
          200,
        );
      },
    );

    final performance = await client.fetchPerformance('1y');

    expect(
      requestedUri.toString(),
      'https://ibkr.example.test/base/v1/performance?period=1Y',
    );
    expect(performance.measure, 'TWR');
    expect(performance.currency, 'NZD');
    expect(performance.startDate, DateTime(2026, 8, 17));
    expect(performance.startNav, 336605.45);
    expect(performance.dates.last, DateTime(2026, 9, 16));
    expect(performance.nav.last, 333989.91);
    expect(performance.cashFlows, const [0, 10000]);
    expect(performance.returns.last, 0.0549);
  });

  test('IBKR client parses broker transaction history', () async {
    Uri? requestedUri;
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test/base/',
        token: 'secret-token',
      ),
      get: (uri, {headers}) async {
        requestedUri = uri;
        return http.Response(
          '''{"read_only":true,"source":"client_portal","account":"****1234","days":3650,"includes_real_time":true,"trades":[{"symbol":"AAPL","name":"Apple Inc","currency":"USD","conid":265598,"quantity":5,"price":192.26,"trade_type":"open","trade_date":"2023-12-11","realized_pnl":12.34,"commission":-1.25}]}''',
          200,
        );
      },
    );

    final trades = await client.fetchTrades();

    expect(
      requestedUri.toString(),
      'https://ibkr.example.test/base/v1/trades?days=3650',
    );
    expect(trades, hasLength(1));
    expect(trades.single.symbol, 'AAPL');
    expect(trades.single.name, 'Apple Inc');
    expect(trades.single.quantity, 5);
    expect(trades.single.price, 192.26);
    expect(trades.single.tradeType, 'open');
    expect(trades.single.tradeDate, DateTime(2023, 12, 11));
    expect(trades.single.realizedPnl, 12.34);
    expect(trades.single.commission, 1.25);
  });

  test('IBKR client reports unavailable broker transaction history', () async {
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'secret-token',
      ),
      get: (uri, {headers}) async => http.Response(
        '{"read_only":true,"source":"native","days":3650,"available":false,"trades":[]}',
        200,
      ),
    );

    final history = await client.fetchTradeHistory();

    expect(history.available, false);
    expect(history.trades, isEmpty);
  });

  test('IBKR historical years are bounded', () {
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'secret-token',
      ),
    );

    expect(
      () => client.fetchHistoricalCandles('AAPL', years: 11),
      throwsRangeError,
    );
  });

  test('IBKR client exposes server error details', () async {
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'secret-token',
      ),
      get: (_, {headers}) async => http.Response(
        '{"error":"IBKR unavailable","detail":"Gateway needs login"}',
        502,
      ),
    );

    expect(
      client.fetchPortfolio(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'Gateway needs login',
        ),
      ),
    );
  });

  test('IBKR client reports empty successful responses clearly', () async {
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'secret-token',
      ),
      get: (_, {headers}) async => http.Response('', 200),
    );

    expect(
      client.fetchPortfolio(),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'IBKR API returned an empty response for /v1/portfolio',
        ),
      ),
    );
  });

  test('IBKR positions use broker valuation and local trade metadata',
      () async {
    final trades = [
      Trade(
        id: 1,
        symbol: 'AAPL',
        name: 'Apple Inc.',
        quantity: 10,
        price: 150,
        tradeType: 'open',
        tradeDate: DateTime(2026, 1, 2),
        realizedPL: 0,
        commission: 0,
      ),
    ];
    final brokerPositions = [
      const IbkrPosition(
        symbol: 'AAPL',
        securityType: 'STK',
        currency: 'USD',
        exchange: 'NASDAQ',
        conid: 265598,
        quantity: 10,
        marketPrice: 200,
        marketValue: 1995,
        averageCost: 150,
        unrealizedPnl: 495,
        realizedPnl: 25,
      ),
      const IbkrPosition(
        symbol: 'USD',
        securityType: 'CASH',
        currency: 'USD',
        exchange: '',
        conid: 0,
        quantity: 100,
        marketPrice: 1,
        marketValue: 100,
        averageCost: 1,
        unrealizedPnl: 0,
        realizedPnl: 0,
      ),
    ];

    final position =
        (await computeIbkrPositions(brokerPositions, trades)).single;

    expect(position.name, 'Apple Inc.');
    expect(position.currentPrice, 200);
    expect(position.currentValue, 1995);
    expect(position.costBasis, 1500);
    expect(position.unrealizedPL, 495);
    expect(position.realizedToday, 25);
    expect(position.change, closeTo(33.3333, 0.001));
    expect(position.firstBuyDate, DateTime(2026, 1, 2));
  });

  testWidgets(
      'stalled historical prices release the IBKR queue after 30 seconds',
      (tester) async {
    final pending = Completer<http.Response>();
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://timeout.example.test',
        token: 'test',
      ),
      historicalPacer: IbkrHistoricalPacer(spacing: Duration.zero),
      get: (uri, {headers}) => pending.future,
    );
    Object? failure;
    final result = client.fetchHistoricalCandles('TIMEOUT').then<void>(
          (_) {},
          onError: (Object error) => failure = error,
        );
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    await result;
    expect(failure, isA<TimeoutException>());
  });

  testWidgets('stalled IBKR trade history ends with a timeout', (tester) async {
    final pending = Completer<http.Response>();
    final client = IbkrApiClient(
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'test-token',
      ),
      get: (uri, {headers}) => pending.future,
    );
    Object? failure;
    final result = client.fetchTradeHistory().then<void>(
          (_) {},
          onError: (Object error) => failure = error,
        );
    await tester.pump();
    await tester.pump(const Duration(seconds: 31));
    expect(failure, isNull);
    await tester.pump(const Duration(seconds: 45));
    await result;
    expect(failure, isA<TimeoutException>());
  });

  test('IBKR settings persist independently per MarketMonk account', () async {
    final accounts = testAccountManager();
    await accounts.init();
    const config = IbkrAccountConfig(
      enabled: true,
      baseUrl: 'https://ibkr.example.test',
      token: 'saved-token',
    );

    await accounts.setIbkrConfig('Default', config);
    final reloaded = testAccountManager();
    await reloaded.init();

    expect(reloaded.ibkrConfigFor('Default'), config);
    expect(reloaded.ibkrConfigFor('Other'), const IbkrAccountConfig());
  });

  test('IBKR performance cache survives AccountManager reinitialization',
      () async {
    final accounts = testAccountManager();
    await accounts.init();
    final series = IbkrPerformanceSeries(
      period: '1Y',
      measure: 'TWR',
      currency: 'NZD',
      startDate: DateTime(2025, 10, 1),
      startNav: 300000,
      dates: [DateTime(2026, 9, 30)],
      nav: const [333989.91],
      cashFlows: const [0],
      returnDates: [DateTime(2025, 10, 1), DateTime(2026, 9, 30)],
      returns: const [0, 0.1169],
    );

    await accounts.cacheIbkrPerformance('Default', series);
    expect(accounts.isIbkrPerformanceCacheFresh('Default', '1Y'), isTrue);

    final reloaded = testAccountManager();
    await reloaded.init();
    final cached = reloaded.ibkrPerformanceCacheFor('Default', '1Y');

    expect(cached, isNotNull);
    expect(cached!.period, '1Y');
    expect(cached.currency, 'NZD');
    expect(cached.nav.single, 333989.91);
    expect(cached.returns.last, 0.1169);
    expect(reloaded.isIbkrPerformanceCacheFresh('Default', '1Y'), isTrue);
  });
}
