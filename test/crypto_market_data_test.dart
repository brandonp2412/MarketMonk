import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:market_monk/crypto_market_data.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/utils.dart';

void main() {
  final monero = cryptoAssetForSymbol('xmr-usd')!;

  test('crypto search uses the existing ticker identity', () async {
    expect(searchCryptoAssets('xmr').single.symbol, 'XMR-USD');
    expect(searchCryptoAssets('monero').single.symbol, 'XMR-USD');
    expect(searchCryptoAssets('unknown'), isEmpty);
    expect(cryptoAssetForSymbol('DOGE-USD')!.krakenPair, 'XDGUSD');
    expect(searchCryptoAssets('xno').single.symbol, 'XNO-USD');
    expect(searchCryptoAssets('nano').single.symbol, 'XNO-USD');
    expect(cryptoAssetForSymbol('XNO-USD')!.llamaId, 'nano');
    expect(cryptoAssetForSymbol('XNO-USD')!.krakenPair, 'NANOUSD');

    final search = YahooFinanceApi(
      searchFetcher: (_) async => http.Response('unavailable', 503),
    );
    addTearDown(search.dispose);
    final results = await search.searchTickers('XMR');
    expect(results.first.symbol, 'XMR-USD');
    expect(results.first.exchange, 'Crypto');
  });

  test('current quote uses DefiLlama without authentication', () async {
    final timestamp = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    final service = CryptoMarketData(
      fetch: (uri) async {
        expect(uri.host, 'coins.llama.fi');
        expect(uri.path, '/prices/current/coingecko:monero');
        return http.Response(
          jsonEncode({
            'coins': {
              'coingecko:monero': {'price': 638.25, 'timestamp': timestamp},
            },
          }),
          200,
        );
      },
    );
    final quote = await service.currentPrice(monero);
    expect(quote.priceUsd, 638.25);
    expect(quote.source, 'DefiLlama');
  });

  test('Kraken supplies current prices when DefiLlama is unavailable',
      () async {
    final service = CryptoMarketData(
      fetch: (uri) async {
        if (uri.host == 'coins.llama.fi') return http.Response('', 503);
        expect(uri.queryParameters['pair'], 'XMRUSD');
        return http.Response(
          jsonEncode({
            'error': [],
            'result': {
              'XXMRZUSD': {
                'c': ['641.75', '0.1'],
              },
            },
          }),
          200,
        );
      },
    );
    final quote = await service.currentPrice(monero);
    expect(quote.priceUsd, 641.75);
    expect(quote.source, 'Kraken');
  });

  test('Kraken intraday has real OHLC and filters old bars', () async {
    final recent = DateTime.now().toUtc().subtract(const Duration(minutes: 10));
    final old = DateTime.now().toUtc().subtract(const Duration(days: 2));
    final service = CryptoMarketData(
      fetch: (uri) async {
        expect(uri.queryParameters['interval'], '5');
        return http.Response(
          jsonEncode({
            'error': [],
            'result': {
              'XXMRZUSD': [
                [
                  old.millisecondsSinceEpoch ~/ 1000,
                  '10',
                  '12',
                  '9',
                  '11',
                  '11',
                  '4.1',
                  1,
                ],
                [
                  recent.millisecondsSinceEpoch ~/ 1000,
                  '600',
                  '610',
                  '590',
                  '605',
                  '604',
                  '10.5',
                  5,
                ],
              ],
              'last': 123,
            },
          }),
          200,
        );
      },
    );
    final bars = await service.intradayHistory(monero, days: 1);
    expect(bars, hasLength(1));
    expect(bars.single.open, 600);
    expect(bars.single.high, 610);
    expect(bars.single.low, 590);
    expect(bars.single.close, 605);
    expect(bars.single.volume, 11);
  });

  test('daily crypto candles use genuine Kraken OHLC', () async {
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day - 30);
    final firstTimestamp =
        DateTime.utc(from.year, from.month, from.day).millisecondsSinceEpoch ~/
            1000;
    final service = CryptoMarketData(
      fetch: (uri) async {
        expect(uri.host, 'api.kraken.com');
        expect(uri.queryParameters['interval'], '1440');
        return http.Response(
          jsonEncode({
            'error': [],
            'result': {
              'XXMRZUSD': [
                [firstTimestamp, '600', '620', '590', '615', '611', '12.5', 10],
              ],
            },
          }),
          200,
        );
      },
    );
    final bars = await service.dailyHistory(monero, from);
    expect(bars, hasLength(1));
    expect(bars.single.open, 600);
    expect(bars.single.high, 620);
    expect(bars.single.low, 590);
    expect(bars.single.close, 615);
  });

  test('long crypto ranges use actual historical daily OHLC', () async {
    final from = DateTime(2020, 1, 1);
    final timestamp = DateTime.utc(2020, 1, 2).millisecondsSinceEpoch ~/ 1000;
    final service = CryptoMarketData(
      fetch: (uri) async {
        expect(uri.host, 'query1.finance.yahoo.com');
        expect(uri.path, '/v8/finance/chart/XMR-USD');
        expect(uri.queryParameters['interval'], '1d');
        return http.Response(
          jsonEncode({
            'chart': {
              'result': [
                {
                  'timestamp': [timestamp],
                  'indicators': {
                    'quote': [
                      {
                        'open': [100.0],
                        'high': [125.0],
                        'low': [92.0],
                        'close': [118.0],
                        'volume': [12345],
                      },
                    ],
                  },
                },
              ],
            },
          }),
          200,
        );
      },
    );
    final bars = await service.dailyHistory(monero, from);
    expect(bars, hasLength(1));
    expect(bars.single.date, DateTime(2020, 1, 2));
    expect(bars.single.high, 125);
    expect(bars.single.low, 92);
    expect(bars.single.volume, 12345);
  });

  test('long history stays within the provider 500-point limit', () async {
    final now = DateTime.now().toUtc();
    final from = now.subtract(const Duration(days: 1100));
    final timestamp = now.millisecondsSinceEpoch ~/ 1000;
    var requests = 0;
    final service = CryptoMarketData(
      fetch: (uri) async {
        if (uri.host == 'query1.finance.yahoo.com') {
          return http.Response('', 503);
        }
        if (uri.path.startsWith('/prices/current/')) {
          return http.Response(
            jsonEncode({
              'coins': {
                'coingecko:monero': {'price': 650.0, 'timestamp': timestamp},
              },
            }),
            200,
          );
        }
        requests++;
        final span = int.parse(uri.queryParameters['span']!);
        expect(span, inInclusiveRange(1, 500));
        final start = int.parse(uri.queryParameters['start']!);
        return http.Response(
          jsonEncode({
            'coins': {
              'coingecko:monero': {
                'prices': [
                  {'timestamp': start, 'price': 500.0 + requests},
                ],
              },
            },
          }),
          200,
        );
      },
    );
    final bars = await service.dailyHistory(monero, from);
    expect(requests, 3);
    expect(bars, hasLength(4));
    expect(bars.last.close, 650.0);
  });

  test(
      'daily crypto prices populate existing SQLite candles without a migration',
      () async {
    final database = Database.connect(NativeDatabase.memory());
    addTearDown(database.close);
    final now = DateTime.now().toUtc();
    final yesterday = DateTime.utc(now.year, now.month, now.day - 1);
    final timestamp = now.millisecondsSinceEpoch ~/ 1000;
    var calls = 0;
    final service = CryptoMarketData(
      fetch: (uri) async {
        calls++;
        if (uri.host == 'api.kraken.com' ||
            uri.host == 'query1.finance.yahoo.com') {
          return http.Response('', 503);
        }
        if (uri.path.startsWith('/prices/current/')) {
          return http.Response(
            jsonEncode({
              'coins': {
                'coingecko:monero': {'price': 640.0, 'timestamp': timestamp},
              },
            }),
            200,
          );
        }
        expect(uri.path, '/chart/coingecko:monero');
        return http.Response(
          jsonEncode({
            'coins': {
              'coingecko:monero': {
                'prices': [
                  {
                    'timestamp': yesterday.millisecondsSinceEpoch ~/ 1000 - 2,
                    'price': 630.0,
                  },
                ],
              },
            },
          }),
          200,
        );
      },
    );
    Future<void> sync() => syncCandles(
          ' xmr-usd ',
          database: database,
          cryptoMarketData: service,
          requiredFrom: yesterday,
        );
    await sync();
    final rows = await database.readCandles('XMR-USD');
    expect(rows, hasLength(2));
    expect(rows.map((row) => row.close), [630.0, 640.0]);
    expect(rows.every((row) => row.rawCurrency == 'USD'), isTrue);
    final afterFirst = calls;
    await sync();
    expect(calls, afterFirst);
  });

  test('any USD pair is crypto without guessing other provider ids', () {
    final uniswap = cryptoAssetForSymbol(' uni7083-usd ')!;
    expect(uniswap.symbol, 'UNI7083-USD');
    expect(uniswap.llamaId, isNull);
    expect(uniswap.krakenPair, isNull);
    expect(uniswap.intradaySource, 'Yahoo');
    expect(cryptoAssetForSymbol('ETH2X-FLI-P-USD'), isNotNull);
    for (final symbol in ['AAPL', 'BRK-B', 'NZDUSD=X', '-USD', 'BTC-EUR']) {
      expect(cryptoAssetForSymbol(symbol), isNull, reason: symbol);
    }
  });

  test('search merges coins from Yahoo search and lookup', () async {
    final api = YahooFinanceApi(
      searchFetcher: (uri) async => http.Response(
        jsonEncode(
          uri.path.endsWith('/lookup')
              ? {
                  'finance': {
                    'result': [
                      {
                        'documents': [
                          {'symbol': 'TONIC-USD', 'shortName': 'Tectonic USD'},
                          {'symbol': 'TON-EUR', 'shortName': 'Toncoin EUR'},
                          {
                            'symbol': 'TON11419-USD',
                            'shortName': 'Toncoin USD',
                          },
                          {
                            'symbol': 'WTON-USD',
                            'shortName': 'Wrapped TON USD',
                          },
                        ],
                      },
                    ],
                  },
                }
              : {
                  'quotes': [
                    {
                      'symbol': 'TON',
                      'shortname': 'Ton Co',
                      'longname': 'Ton Co',
                      'exchange': 'NYQ',
                      'quoteType': 'EQUITY',
                    },
                    {
                      'symbol': 'WTON-USD',
                      'shortname': 'Wrapped TON USD',
                      'quoteType': 'CRYPTOCURRENCY',
                    },
                  ],
                },
        ),
        200,
      ),
    );
    addTearDown(api.dispose);
    final results = await api.searchTickers('ton');
    expect(
      results.map((result) => result.symbol),
      ['TON', 'WTON-USD', 'TON11419-USD', 'TONIC-USD'],
    );
    expect(results[2].longname, 'Toncoin');
    expect(results[2].exchange, 'Crypto');
  });

  test('Yahoo-only coins never ask another provider for prices', () async {
    final now = DateTime.now().toUtc();
    final recent = now.subtract(const Duration(minutes: 10));
    final intervals = <String>[];
    final service = CryptoMarketData(
      fetch: (uri) async {
        expect(uri.host, 'query1.finance.yahoo.com');
        expect(uri.path, '/v8/finance/chart/PEPE24478-USD');
        intervals.add(uri.queryParameters['interval']!);
        return http.Response(
          jsonEncode({
            'chart': {
              'result': [
                {
                  'timestamp': [
                    now
                            .subtract(const Duration(days: 9))
                            .millisecondsSinceEpoch ~/
                        1000,
                    recent.millisecondsSinceEpoch ~/ 1000,
                  ],
                  'indicators': {
                    'quote': [
                      {
                        'open': [0.000004, 0.0000042],
                        'high': [0.000005, 0.0000044],
                        'low': [0.000003, 0.0000041],
                        'close': [0.0000045, 0.0000043],
                        'volume': [10, null],
                      },
                    ],
                  },
                },
              ],
            },
          }),
          200,
        );
      },
    );
    final pepe = cryptoAssetForSymbol('PEPE24478-USD')!;
    final daily =
        await service.dailyHistory(pepe, now.subtract(const Duration(days: 9)));
    expect(daily, hasLength(2));
    expect(daily.last.date, DateTime(recent.year, recent.month, recent.day));
    final intraday = await service.intradayHistory(pepe, days: 1);
    expect(intraday.single.close, 0.0000043);
    await service.intradayHistory(pepe, days: 5);
    expect(intervals, ['1d', '5m', '15m']);
  });

  test('a coin younger than the requested range is not refetched', () async {
    final database = Database.connect(NativeDatabase.memory());
    addTearDown(database.close);
    final now = DateTime.now().toUtc();
    var calls = 0;
    final service = CryptoMarketData(
      fetch: (_) async {
        calls++;
        return http.Response(
          jsonEncode({
            'chart': {
              'result': [
                {
                  'timestamp': [now.millisecondsSinceEpoch ~/ 1000],
                  'indicators': {
                    'quote': [
                      {
                        'open': [1.0],
                        'high': [1.2],
                        'low': [0.9],
                        'close': [1.1],
                      },
                    ],
                  },
                },
              ],
            },
          }),
          200,
        );
      },
    );
    for (var i = 0; i < 2; i++) {
      await syncCandles(
        'YOUNG123-USD',
        database: database,
        cryptoMarketData: service,
        requiredFrom: now.subtract(const Duration(days: 400)),
      );
    }
    expect(calls, 1);
    await syncCandles(
      'YOUNG123-USD',
      database: database,
      cryptoMarketData: service,
      requiredFrom: now.subtract(const Duration(days: 800)),
    );
    expect(calls, 2);
  });

  test('small prices and quantities keep their precision', () {
    expect(fmtNativeCurrency(0.0000042634, 'USD'), endsWith('0.000004263'));
    expect(fmtNativeCurrency(0.2195314, 'USD'), endsWith('0.2195'));
    expect(fmtNativeCurrency(0.5, 'USD'), endsWith('0.50'));
    expect(fmtNativeCurrency(1234.567, 'USD'), endsWith('1,234.57'));
    expect(editablePrice(0.0000042634), '0.00000426340');
    expect(editablePrice(187.33999), '187.34');
    expect(editableQuantity(0.00012345), '0.00012345');
    expect(editableQuantity(10), '10.0000');
  });
}
