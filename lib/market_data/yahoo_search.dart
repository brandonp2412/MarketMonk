import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:market_monk/background_network_coordinator.dart';
import 'package:market_monk/crypto_market_data.dart';
import 'package:market_monk/logging.dart';
import 'package:market_monk/market_data/web_market_uri.dart';

class YahooFinanceApi {
  static const String _baseUrl =
      'https://query1.finance.yahoo.com/v1/finance/search';

  final Future<http.Response> Function(Uri) _searchFetcher;
  Timer? _debounceTimer;
  Completer<List<StockResult>>? _pendingSearch;
  String? _pendingQuery;

  YahooFinanceApi({Future<http.Response> Function(Uri)? searchFetcher})
      : _searchFetcher = searchFetcher ?? ((uri) => marketDataGet(uri));

  Future<List<StockResult>> searchTickers(String query) {
    final trimmedQuery = query.trim();
    if (trimmedQuery.isEmpty) {
      cancelPendingSearch();
      return Future.value([]);
    }

    final pending = _pendingSearch;
    if (_pendingQuery == trimmedQuery && pending != null) {
      return pending.future;
    }

    cancelPendingSearch();
    final completer = Completer<List<StockResult>>();
    _pendingSearch = completer;
    _pendingQuery = trimmedQuery;

    _debounceTimer = Timer(const Duration(milliseconds: 300), () async {
      try {
        final result = await _performSearch(trimmedQuery);
        if (!completer.isCompleted) completer.complete(result);
      } catch (error, stackTrace) {
        talker.handle(error, stackTrace, 'Ticker search request failed');
        if (!completer.isCompleted) completer.complete([]);
      } finally {
        if (identical(_pendingSearch, completer)) {
          _pendingSearch = null;
          _pendingQuery = null;
          _debounceTimer = null;
        }
      }
    });

    return completer.future;
  }

  Future<List<StockResult>> _performSearch(String query) =>
      backgroundNetworkCoordinator.coalesce<List<StockResult>>(
        'yahoo.search',
        query,
        () async {
          final crypto = searchCryptoAssets(query)
              .map(
                (asset) => StockResult(
                  symbol: asset.symbol,
                  shortname: asset.name,
                  longname: asset.name,
                  exchange: 'Crypto',
                ),
              )
              .toList();
          final lookup = _lookupCrypto(query);
          List<StockResult> merge(Iterable<StockResult> found) {
            final seen = <String>{};
            return [
              for (final result in [...crypto, ...found])
                if (seen.add(result.symbol)) result,
            ];
          }

          try {
            final response = await _searchFetcher(
              Uri.parse('$_baseUrl?q=${Uri.encodeComponent(query)}'),
            ).timeout(const Duration(seconds: 5));

            if (response.statusCode != 200) {
              talker.warning(
                'Ticker search returned HTTP ${response.statusCode}',
              );
              return merge(await lookup);
            }

            final Map<String, dynamic> data = json.decode(response.body);
            final List<dynamic> quotes = data['quotes'] ?? [];

            // Include EQUITYs, ETFs, and ETNs — all have tradeable candle data.
            const tradeable = {'EQUITY', 'ETF', 'ETN'};
            final matches = [
              for (final quote in quotes)
                if (tradeable.contains(quote['quoteType']))
                  StockResult.fromJson(quote)
                else if (quote['quoteType'] == 'CRYPTOCURRENCY')
                  ..._cryptoResult(quote['symbol'], quote['shortname']),
            ];
            return merge([...matches, ...await lookup]);
          } catch (error, stackTrace) {
            talker.handle(error, stackTrace, 'Ticker search request failed');
            return merge(await lookup);
          }
        },
      );

  static final _coinIdSuffix = RegExp(r'\d+$');

  static Iterable<StockResult> _cryptoResult(Object? symbol, Object? name) {
    if (symbol is! String || cryptoAssetForSymbol(symbol) == null) {
      return const [];
    }
    final label = name is String && name.isNotEmpty
        ? name.replaceFirst(RegExp(r' USD$'), '')
        : symbol;
    return [
      StockResult(
        symbol: symbol,
        shortname: label,
        longname: label,
        exchange: 'Crypto',
      ),
    ];
  }

  /// Yahoo's general search omits many coins that its lookup endpoint lists.
  Future<List<StockResult>> _lookupCrypto(String query) async {
    try {
      final response = await _searchFetcher(
        Uri.https('query1.finance.yahoo.com', '/v1/finance/lookup', {
          'query': query,
          'type': 'cryptocurrency',
          'count': '100',
          'formatted': 'false',
        }),
      ).timeout(const Duration(seconds: 5));
      if (response.statusCode != 200) {
        talker.warning('Crypto lookup returned HTTP ${response.statusCode}');
        return const [];
      }
      final data = json.decode(response.body) as Map<String, dynamic>;
      final results = (data['finance'] as Map<String, dynamic>?)?['result'];
      if (results is! List || results.isEmpty) return const [];
      final documents = (results.first as Map<String, dynamic>)['documents'];
      if (documents is! List) return const [];
      final coins = [
        for (final document in documents)
          ..._cryptoResult(document['symbol'], document['shortName']),
      ];
      final wanted = query.toUpperCase();
      bool isExact(StockResult coin) {
        final ticker = coin.symbol.substring(0, coin.symbol.length - 4);
        return ticker == wanted ||
            ticker.replaceFirst(_coinIdSuffix, '') == wanted ||
            coin.longname.toUpperCase() == wanted;
      }

      return [
        ...coins.where(isExact),
        ...coins.where((coin) => !isExact(coin)),
      ];
    } catch (error, stackTrace) {
      talker.handle(error, stackTrace, 'Crypto lookup failed');
      return const [];
    }
  }

  void cancelPendingSearch() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final pending = _pendingSearch;
    _pendingSearch = null;
    _pendingQuery = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete([]);
    }
  }

  void dispose() => cancelPendingSearch();
}

class StockResult {
  final String symbol;
  final String shortname;
  final String longname;
  final String exchange;

  StockResult({
    required this.symbol,
    required this.shortname,
    required this.longname,
    required this.exchange,
  });

  factory StockResult.fromJson(Map<String, dynamic> json) {
    return StockResult(
      symbol: json['symbol'] ?? '',
      shortname: json['shortname'] ?? '',
      longname: json['longname'] ?? '',
      exchange: json['exchange'] ?? '',
    );
  }

  @override
  String toString() =>
      '$symbol ($exchange) - ${longname.isNotEmpty ? longname : shortname}';
}
