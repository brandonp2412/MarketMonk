import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:http/http.dart' as http;
import 'package:market_monk/background_network_coordinator.dart';
import 'package:market_monk/crypto_market_data.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/logging.dart';
import 'package:market_monk/market_data/web_market_uri.dart';

/// Timestamped stock bars kept separate from the daily portfolio cache.
class IntradaySeries {
  /// Raw quote currency, including Yahoo's cent-based codes such as GBp.
  final String currency;

  /// Provider that supplied these bars, which may be Yahoo after IBKR fails.
  final String source;

  final bool isDaily;

  /// UTC observations in ascending order, without duplicate timestamps.
  final List<IbkrHistoricalCandle> candles;

  /// Creates an immutable, ordered series and rejects unusable prices.
  IntradaySeries({
    required this.currency,
    required this.source,
    this.isDaily = false,
    required List<IbkrHistoricalCandle> candles,
  }) : candles = _normalize(candles);

  static List<IbkrHistoricalCandle> _normalize(
    List<IbkrHistoricalCandle> candles,
  ) {
    final byTimestamp = <int, IbkrHistoricalCandle>{};
    for (final candle in candles) {
      if (!candle.date.isUtc ||
          ![
            candle.open,
            candle.high,
            candle.low,
            candle.close,
          ].every((price) => price.isFinite && price > 0)) {
        continue;
      }
      byTimestamp[candle.date.millisecondsSinceEpoch] = candle;
    }
    final sorted = byTimestamp.values.toList()
      ..sort((a, b) => a.date.compareTo(b.date));
    if (sorted.isEmpty) throw StateError('No intraday prices available');
    return List.unmodifiable(sorted);
  }
}

/// Loads short stock ranges from IBKR with Yahoo fallback and a five-minute cache.
class IntradayMarketData {
  static const _maxConcurrentYahooRequests = 2;
  static const _minYahooRequestInterval = Duration(milliseconds: 250);
  static const _defaultYahooRateLimitCooldown = Duration(minutes: 1);

  final Future<http.Response> Function(Uri) _yahooGet;
  final Future<void> Function(Duration) _retryDelay;
  final Queue<Completer<void>> _yahooWaiters = Queue();
  int _activeYahooRequests = 0;
  DateTime? _nextYahooRequestAt;
  DateTime? _yahooCooldownUntil;
  final Future<IbkrHistoricalSeries> Function(IbkrAccountConfig, String, int)
      _ibkrFetch;
  final Future<List<IbkrHistoricalSeries>> Function(IbkrAccountConfig, int)?
      _ibkrPortfolioFetch;
  final _portfolioBatchAt = <(IbkrAccountConfig, int), DateTime>{};
  final DateTime Function() _now;
  final Duration _brokerTimeout;
  final _cache = <(String, int, IbkrAccountConfig),
      ({DateTime fetchedAt, IntradaySeries series})>{};

  /// Allows provider requests and time to be substituted for deterministic tests.
  IntradayMarketData({
    Future<http.Response> Function(Uri)? yahooGet,
    Future<void> Function(Duration)? retryDelay,
    Future<IbkrHistoricalSeries> Function(IbkrAccountConfig, String, int)?
        ibkrFetch,
    Future<List<IbkrHistoricalSeries>> Function(IbkrAccountConfig, int)?
        ibkrPortfolioFetch,
    DateTime Function()? now,
    Duration brokerTimeout = const Duration(seconds: 12),
  })  : _yahooGet = yahooGet ?? _getYahoo,
        _retryDelay = retryDelay ?? Future.delayed,
        _ibkrFetch = ibkrFetch ??
            ((config, symbol, days) =>
                IbkrApiClient(config).fetchIntradayCandles(symbol, days: days)),
        _ibkrPortfolioFetch = ibkrPortfolioFetch ??
            (ibkrFetch == null
                ? ((config, days) =>
                    IbkrApiClient(config).fetchIntradayPortfolio(days: days))
                : null),
        _now = now ?? DateTime.now,
        _brokerTimeout = brokerTimeout;

  static Future<http.Response> _getYahoo(Uri uri) =>
      marketDataGet(uri, headers: {'User-Agent': 'Mozilla/5.0'});

  /// Uses minute bars for one session and 15-minute bars for five trading days.
  Future<IntradaySeries> fetch(
    String symbol, {
    int days = 1,
    IbkrAccountConfig config = const IbkrAccountConfig(),
    bool forceRefresh = false,
    Duration? brokerTimeout,
  }) {
    if (days != 1 && days != 5) {
      throw ArgumentError.value(days, 'days', 'Expected 1 or 5');
    }
    final canonicalSymbol = symbol.trim().toUpperCase();
    final key = (canonicalSymbol, days, config);
    final cached = _cache[key];
    if (!forceRefresh &&
        cached != null &&
        _now().difference(cached.fetchedAt) < const Duration(minutes: 5)) {
      return Future.value(cached.series);
    }
    return backgroundNetworkCoordinator.coalesce<IntradaySeries>(
      'market.intraday',
      (this, key, brokerTimeout),
      () async {
        IntradaySeries? series;
        final cryptoAsset = cryptoAssetForSymbol(canonicalSymbol);
        if (cryptoAsset != null) {
          series = IntradaySeries(
            currency: 'USD',
            source: cryptoAsset.intradaySource,
            candles: await CryptoMarketData().intradayHistory(
              cryptoAsset,
              days: days,
            ),
          );
        }
        if (series == null && config.isConfigured) {
          try {
            final result = await backgroundNetworkCoordinator.observe(
              'ibkr.intradayAttempt',
              () => _ibkrFetch(
                config,
                canonicalSymbol,
                days,
              ).timeout(brokerTimeout ?? _brokerTimeout),
            );
            series = IntradaySeries(
              currency: result.currency,
              source: 'IBKR',
              candles: result.candles,
            );
          } catch (error, stackTrace) {
            talker.handle(
              error,
              stackTrace,
              'IBKR intraday unavailable; trying Yahoo',
            );
          }
        }
        if (series == null && cryptoAsset != null) {
          throw StateError('Crypto intraday prices unavailable');
        }
        series ??= await _fetchYahoo(canonicalSymbol, days);
        if (_cache.length >= 256) _cache.remove(_cache.keys.first);
        _cache[key] = (fetchedAt: _now(), series: series);
        return series;
      },
    );
  }

  /// Seeds held-stock prices with one request, retaining compatibility with older proxies.
  Future<bool> prefetchPortfolio(
    IbkrAccountConfig config, {
    required int days,
    bool forceRefresh = false,
  }) async {
    final fetch = _ibkrPortfolioFetch;
    if (!config.isConfigured || fetch == null) return false;
    final previous = _portfolioBatchAt[(config, days)];
    if (!forceRefresh &&
        previous != null &&
        _now().difference(previous) < const Duration(minutes: 5)) return true;
    try {
      return await backgroundNetworkCoordinator.coalesce(
        'market.intradayPortfolio',
        (this, config, days),
        () async {
          final series = await backgroundNetworkCoordinator.observe(
            'ibkr.intradayPortfolioAttempt',
            () => fetch(config, days).timeout(_brokerTimeout),
          );
          final fetchedAt = _now();
          for (final item in series) {
            final normalized = IntradaySeries(
              currency: item.currency,
              source: 'IBKR',
              candles: item.candles,
            );
            if (_cache.length >= 256) _cache.remove(_cache.keys.first);
            _cache[(item.symbol.trim().toUpperCase(), days, config)] = (
              fetchedAt: fetchedAt,
              series: normalized,
            );
          }
          _portfolioBatchAt[(config, days)] = fetchedAt;
          return true;
        },
      );
    } catch (error, stackTrace) {
      talker.handle(
        error,
        stackTrace,
        'IBKR batch intraday unavailable; using fallback prices',
      );
      return false;
    }
  }

  Future<http.Response> _limitedYahooGet(Uri uri) async {
    if (_activeYahooRequests >= _maxConcurrentYahooRequests) {
      final waiter = Completer<void>();
      _yahooWaiters.addLast(waiter);
      await waiter.future;
    } else {
      _activeYahooRequests++;
    }
    try {
      final cooldownUntil = _yahooCooldownUntil;
      if (cooldownUntil != null && cooldownUntil.isAfter(_now())) {
        throw StateError(
          'Yahoo Finance is rate-limited until ${cooldownUntil.toLocal()}',
        );
      }
      final now = _now();
      final nextRequestAt = _nextYahooRequestAt;
      final requestAt = nextRequestAt == null || nextRequestAt.isBefore(now)
          ? now
          : nextRequestAt.add(_minYahooRequestInterval);
      _nextYahooRequestAt = requestAt;
      if (requestAt.isAfter(now)) {
        await _retryDelay(requestAt.difference(now));
      }
      final cooldownAfterWait = _yahooCooldownUntil;
      if (cooldownAfterWait != null && cooldownAfterWait.isAfter(_now())) {
        throw StateError(
          'Yahoo Finance is rate-limited until '
          '${cooldownAfterWait.toLocal()}',
        );
      }
      return await backgroundNetworkCoordinator.observe(
        'yahoo.intradayRequest',
        () => _yahooGet(uri).timeout(const Duration(seconds: 15)),
      );
    } finally {
      if (_yahooWaiters.isNotEmpty) {
        _yahooWaiters.removeFirst().complete();
      } else {
        _activeYahooRequests--;
      }
    }
  }

  Future<http.Response> _requestYahooWithRetry(Uri uri) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final requestUri =
            attempt == 0 ? uri : uri.replace(host: 'query2.finance.yahoo.com');
        final response = await _limitedYahooGet(requestUri);
        if (response.statusCode == 429) {
          _yahooCooldownUntil = _retryTime(response);
          return response;
        }
        if (response.statusCode == 200 ||
            attempt == 2 ||
            !{429, 500, 502, 503, 504}.contains(response.statusCode)) {
          return response;
        }
      } catch (_) {
        if (attempt == 2) rethrow;
      }
      await _retryDelay(Duration(milliseconds: 400 * (1 << attempt)));
    }
    throw StateError('Yahoo intraday request failed after retries');
  }

  DateTime _retryTime(http.Response response) {
    final retryAfter = response.headers['retry-after'];
    if (retryAfter != null) {
      final seconds = int.tryParse(retryAfter.trim());
      if (seconds != null && seconds > 0) {
        return _now().add(Duration(seconds: seconds));
      }
      DateTime? date;
      try {
        date = HttpDate.parse(retryAfter);
      } on FormatException {
        date = null;
      }
      if (date != null && date.isAfter(_now())) return date;
    }
    return _now().add(_defaultYahooRateLimitCooldown);
  }

  Future<IntradaySeries> _fetchYahoo(
    String symbol,
    int days, {
    bool daily = false,
  }) =>
      backgroundNetworkCoordinator.observe('yahoo.intraday', () async {
        // Yahoo's chart endpoint accepts range and intraday interval parameters.
        // https://github.com/ranaroussi/yfinance/blob/main/yfinance/scrapers/history.py
        final uri = Uri.https(
          'query1.finance.yahoo.com',
          '/v8/finance/chart/$symbol',
          {
            'range': '${days}d',
            'interval': switch (true) {
              _ when daily => '1d',
              _ when days == 1 => '1m',
              _ => '15m',
            },
            'includePrePost': daily ? 'false' : 'true',
          },
        );
        final response = await _requestYahooWithRetry(uri);
        if (!daily && days == 1) {
          dynamic payload;
          try {
            payload = jsonDecode(response.body);
          } on FormatException {
            payload = null;
          }
          final chart = payload is Map ? payload['chart'] : null;
          final error = chart is Map ? chart['error'] : null;
          final description = error is Map ? error['description'] : null;
          if (description is String &&
              RegExp(
                r'fixed[ -]price',
                caseSensitive: false,
              ).hasMatch(description)) {
            return _fetchYahoo(symbol, days, daily: true);
          }
        }
        if (response.statusCode != 200) {
          throw StateError(
            'Yahoo intraday returned HTTP ${response.statusCode}',
          );
        }
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        final chart = body['chart'] as Map<String, dynamic>?;
        if (chart?['error'] != null) {
          throw StateError('Yahoo intraday prices unavailable for $symbol');
        }
        final results = chart?['result'] as List?;
        if (results == null || results.isEmpty) {
          throw StateError('No Yahoo intraday prices available for $symbol');
        }
        final result = results.first as Map<String, dynamic>;
        final meta = result['meta'] as Map<String, dynamic>?;
        final dailyValuation =
            daily || (days == 1 && meta?['instrumentType'] == 'MUTUALFUND');
        final timestamps = result['timestamp'] as List? ?? [];
        final quotes =
            (result['indicators'] as Map<String, dynamic>?)?['quote'] as List?;
        if ((quotes == null || quotes.isEmpty) && !dailyValuation) {
          throw StateError('No Yahoo intraday prices available for $symbol');
        }
        final quote = quotes == null || quotes.isEmpty
            ? <String, dynamic>{}
            : quotes.first as Map<String, dynamic>;
        num? numberAt(String field, int index) {
          final values = quote[field] as List?;
          final value =
              values != null && index < values.length ? values[index] : null;
          return value is num && value.isFinite ? value : null;
        }

        final candles = <IbkrHistoricalCandle>[];
        for (var i = 0; i < timestamps.length; i++) {
          final timestamp = timestamps[i];
          final close = numberAt('close', i);
          final open = numberAt('open', i) ?? (dailyValuation ? close : null);
          final high = numberAt('high', i) ?? (dailyValuation ? close : null);
          final low = numberAt('low', i) ?? (dailyValuation ? close : null);
          if (timestamp is! num ||
              !timestamp.isFinite ||
              timestamp <= 0 ||
              open == null ||
              high == null ||
              low == null ||
              close == null) {
            continue;
          }
          final volume = numberAt('volume', i)?.toInt() ?? 0;
          candles.add(
            IbkrHistoricalCandle(
              date: DateTime.fromMillisecondsSinceEpoch(
                (timestamp * 1000).round(),
                isUtc: true,
              ),
              open: open.toDouble(),
              high: high.toDouble(),
              low: low.toDouble(),
              close: close.toDouble(),
              volume: volume < 0 ? 0 : volume,
            ),
          );
        }
        if (candles.isEmpty && dailyValuation) {
          final price = meta?['regularMarketPrice'];
          final timestamp = meta?['regularMarketTime'];
          if (price is num &&
              price.isFinite &&
              price > 0 &&
              timestamp is num &&
              timestamp.isFinite &&
              timestamp > 0) {
            candles.add(
              IbkrHistoricalCandle(
                date: DateTime.fromMillisecondsSinceEpoch(
                  (timestamp * 1000).round(),
                  isUtc: true,
                ),
                open: price.toDouble(),
                high: price.toDouble(),
                low: price.toDouble(),
                close: price.toDouble(),
                volume: 0,
              ),
            );
          }
        }
        return IntradaySeries(
          currency: meta?['currency'] as String? ?? 'USD',
          source: meta?['source'] as String? ?? 'Yahoo',
          isDaily: dailyValuation,
          candles: candles,
        );
      });
}
