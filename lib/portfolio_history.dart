import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:market_monk/accounts/account_manager.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/holdings_page.dart' show tradesFromIbkr;
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/logging.dart';
import 'package:market_monk/portfolio_allocation.dart';
import 'package:market_monk/portfolio_returns.dart';
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/temporal_currency_returns.dart';
import 'package:market_monk/utils.dart';

typedef PortfolioCandleSync = Future<void> Function(
  String symbol,
  DateTime from,
  IbkrAccountConfig config,
);

typedef PortfolioHistoricalRate = Future<double> Function(
  String currency,
  DateTime date,
);

DateTime? portfolioInception(IbkrPerformanceSeries? performance) {
  if (performance == null ||
      performance.dates.length != performance.nav.length) {
    return null;
  }
  for (var index = 0; index < performance.dates.length; index++) {
    if (performance.nav[index].isFinite && performance.nav[index] > 0) {
      return performance.dates[index];
    }
  }
  return performance.dates.firstOrNull;
}

class PortfolioHistory {
  final List<Trade> trades;
  final Map<String, List<StoredCandle>> candles;
  final Map<DateTime, Map<String, double>> rates;

  const PortfolioHistory({
    required this.trades,
    required this.candles,
    required this.rates,
  });

  Map<String, double>? rateAt(DateTime? date) {
    if (date == null) return null;
    return rates[date] ??
        rates[DateTime(date.year, date.month, date.day)] ??
        rates[temporalFxDay(date)];
  }

  /// Unrealised gain at the selected date, not today's gain.
  PortfolioReturn? holdingsReturnAt(
    List<PortfolioAllocation> allocation,
    DateTime date,
    String code,
    double spot,
  ) {
    final cutoff = temporalFxDay(date);
    final rate = code == 'USD' ? 1.0 : rateAt(date)?[code];
    if (rate == null || spot <= 0 || !spot.isFinite) return null;
    var basis = 0.0;
    var value = 0.0;
    for (final item in allocation.where((item) => !item.isCash)) {
      final ordered = trades
          .where(
            (t) =>
                t.symbol == item.symbol &&
                !temporalFxDay(t.tradeDate).isAfter(cutoff),
          )
          .toList()
        ..sort((a, b) {
          final order = a.tradeDate.compareTo(b.tradeDate);
          return order == 0 ? a.id.compareTo(b.id) : order;
        });
      var shares = 0.0;
      var cost = 0.0;
      for (final trade in ordered) {
        if (trade.quantity > 0) {
          final price = verifiedTradeAmountUsd(trade, trade.price);
          final fx = code == 'USD' ? 1.0 : rateAt(trade.tradeDate)?[code];
          if (price == null || fx == null) return null;
          cost += trade.quantity * price * fx;
        } else if (trade.quantity < 0) {
          if (shares <= 0 || shares + trade.quantity < -1e-6) return null;
          cost *= (shares + trade.quantity).clamp(0, shares) / shares;
        }
        shares += trade.quantity;
      }
      if (shares <= 0 || cost <= 0) return null;
      basis += cost;
      value += item.value * rate;
    }
    return PortfolioReturn((value - basis) / spot, basis / spot);
  }

  List<PortfolioAllocation>? allocationAt({
    required List<Position> positions,
    required DateTime? date,
    IbkrPerformanceSeries? performance,
    double? currentCashUsd,
    double? accountValueUsd,
  }) {
    final index = date == null || performance == null
        ? null
        : accountNetAssetValueIndexAt(performance, date);
    if (date != null && performance != null && index == null) return null;
    final valuationDate = index == null ? date : performance!.dates[index];
    final dayRates = rateAt(valuationDate);
    final nav = index == null ? null : performance!.nav[index];
    final navRate = performance == null
        ? null
        : dayRates?[performance.currency.toUpperCase()];
    if (nav != null && navRate == null) return null;
    return portfolioAllocationAt(
      positions: positions,
      trades: trades,
      candles: candles,
      date: valuationDate,
      cashValueUsd: currentCashUsd,
      historicalAccountValueUsd:
          accountValueUsd ?? (nav == null ? null : nav / navRate!),
      currencyRates: dayRates,
    );
  }
}

/// Stable identity for a completed on-disk portfolio history snapshot.
/// Market prices and NAV values may change without invalidating prior-period
/// coverage; transactions or holdings must invalidate the checkpoint.
String portfolioHistoryCacheSignature({
  required List<Position> positions,
  required IbkrTradeHistory? trades,
  required IbkrPerformanceSeries? performance,
}) {
  final holdings = [
    for (final position in positions)
      '${position.symbol}:${position.netShares}',
  ]..sort();
  final payload = jsonEncode({
    'holdings': holdings,
    'trades': trades?.toJson(),
    'inception': performance?.startDate?.toUtc().toIso8601String(),
  });
  var hash = 0x811c9dc5;
  for (final codeUnit in payload.codeUnits) {
    hash = ((hash ^ codeUnit) * 0x01000193) & 0xffffffff;
  }
  return 'v1-${hash.toRadixString(16)}';
}

/// Returns true when the local candle and FX cache can reconstruct every
/// daily period supported by the saved broker NAV history. A handful of
/// partially cached dates must not be mistaken for a complete period ruler.
/// Intraday periods are checked independently against their short-lived cache.
bool cachedPortfolioDailyPeriodsComplete({
  required PortfolioHistory history,
  required List<Position> positions,
  required IbkrPerformanceSeries? performance,
  DateTime? now,
}) {
  if (performance == null || performance.dates.isEmpty || positions.isEmpty) {
    return false;
  }
  final first = portfolioInception(performance);
  if (first == null) return false;
  final today = now ?? DateTime.now();
  var expected = 0;
  for (final period in portfolioFortnightlyPeriods(today, first).skip(1)) {
    final cutoff = portfolioReturnCutoff(period, today)!;
    // A sparse NAV cache can report only "yesterday" even for a portfolio
    // that has months of missing periods. That is NOT complete history.
    if (accountNetAssetValueIndexAt(performance, cutoff) == null) return false;
    expected++;
    if (history.allocationAt(
          positions: positions,
          date: cutoff,
          performance: performance,
        ) ==
        null) {
      return false;
    }
  }
  return expected > 0;
}

Future<PortfolioHistory> loadPortfolioHistory({
  required AccountManager accounts,
  required String accountName,
  required List<Position> positions,
  required Database database,
  DateTime? now,
  bool forceRefresh = false,
  bool cacheOnly = false,
  bool preferCachedBrokerTrades = false,
  Iterable<DateTime> valuationDates = const [],
  Future<IbkrTradeHistory> Function(IbkrAccountConfig)? tradeLoader,
  PortfolioCandleSync? candleSync,
  PortfolioHistoricalRate? rateLoader,
}) async {
  final config = accounts.ibkrConfigFor(accountName);
  var brokerHistory =
      config.enabled ? accounts.ibkrTradeHistoryCacheFor(accountName) : null;
  if (!cacheOnly &&
      !(preferCachedBrokerTrades && brokerHistory?.available == true) &&
      config.isConfigured &&
      (forceRefresh || !accounts.isIbkrTradeHistoryCacheFresh(accountName))) {
    try {
      final loaded = await (tradeLoader?.call(config) ??
          IbkrApiClient(config).fetchTradeHistory());
      if (loaded.available) {
        await accounts.cacheIbkrTradeHistory(accountName, loaded);
        brokerHistory = loaded;
      } else if (brokerHistory?.available != true) {
        throw StateError('IBKR transaction history is unavailable');
      }
    } catch (error, stack) {
      if (brokerHistory?.available != true) rethrow;
      talker.handle(error, stack, 'Using cached IBKR portfolio trades');
    }
  }
  final reportedTrades = switch (true) {
    _ when (brokerHistory?.available == true) && (cacheOnly) =>
      tradesFromIbkr(brokerHistory!.trades),
    _ when (brokerHistory?.available == true) =>
      await enrichHistoricalTradeRates(tradesFromIbkr(brokerHistory!.trades)),
    _ =>
      await ProfileDataRepository(database).readTradesForAccount(accountName),
  };
  final performance = config.enabled
      ? accounts.ibkrPerformanceCacheFor(accountName, '1Y')
      : null;
  final today = now ?? DateTime.now();
  final starts = [
    if (portfolioInception(performance) case final inception?) inception,
    ...reportedTrades.map((trade) => trade.tradeDate),
  ];
  final from = switch (true) {
    _ when starts.isEmpty => today.subtract(defaultMarketCandleLookback),
    _ => starts
        .reduce((a, b) => a.isBefore(b) ? a : b)
        .subtract(const Duration(days: 7))
  };
  final dates = <DateTime>{
    if (portfolioInception(performance) case final inception?) inception,
    // Preserve legacy valuation dates for other consumers of PortfolioHistory.
    for (var period = 1; period < firstIntradayPeriod; period++)
      if (performance != null)
        if (accountNetAssetValueIndexAt(
          performance,
          portfolioReturnCutoff(period, today)!,
        )
            case final index?)
          performance.dates[index],
    for (final period in portfolioFortnightlyPeriods(
      today,
      portfolioInception(performance),
    ).skip(1))
      if (performance != null)
        if (accountNetAssetValueIndexAt(
          performance,
          portfolioReturnCutoff(period, today)!,
        )
            case final index?)
          performance.dates[index],
  };
  if (performance == null && starts.isNotEmpty) {
    final inception = starts.reduce((a, b) => a.isBefore(b) ? a : b);
    for (final period
        in portfolioFortnightlyPeriods(today, inception).skip(1)) {
      dates.add(portfolioReturnCutoff(period, today)!);
    }
  }
  for (final date in valuationDates) {
    dates.add(date);
    if (performance != null) {
      if (accountNetAssetValueIndexAt(performance, date) case final index?) {
        dates.add(performance.dates[index]);
      }
    }
  }
  final sharesByDate = {
    for (final date in dates)
      date: portfolioSharesAt(
        positions: positions,
        trades: reportedTrades,
        date: date,
      ),
  };
  final candles = <String, List<StoredCandle>>{};
  final currentSymbols = {
    for (final position in positions)
      if (position.netShares != 0) position.symbol,
  };
  final symbols = {
    ...currentSymbols,
    ...reportedTrades.map((trade) => trade.symbol),
  };
  Future<List<StoredCandle>> readCandles(String symbol) async {
    final query = database.candles.select()
      ..where((row) => row.symbol.equals(canonicalMarketSymbol(symbol)))
      ..orderBy([(row) => OrderingTerm.asc(row.date)]);
    if (starts.isNotEmpty) {
      query.where((row) => row.date.isBiggerOrEqualValue(from));
    }
    final rows = await query.get();
    return [
      for (final row in rows) row.copyWith(date: canonicalMarketDay(row.date)),
    ];
  }

  // A slow broker/Yahoo request must not block every other holding in turn.
  // Keep concurrency bounded to avoid overwhelming the broker or SQLite.
  final symbolList = symbols.toList();
  const maxConcurrentCandleSyncs = 4;
  for (var offset = 0;
      offset < symbolList.length;
      offset += maxConcurrentCandleSyncs) {
    final batch = symbolList.skip(offset).take(maxConcurrentCandleSyncs);
    await Future.wait(
      batch.map((symbol) async {
        var stored = await readCandles(symbol);
        final missingDates = [
          for (final date in dates)
            if ((sharesByDate[date]![symbol] ?? 0) > 1e-6 &&
                !stored.any(
                  (candle) =>
                      !candle.date.isAfter(date) &&
                      date.difference(candle.date).inDays <= 7 &&
                      candle.close.isFinite &&
                      candle.close > 0,
                ))
              date,
        ]..sort();
        final covered = missingDates.isEmpty && dates.isNotEmpty;
        final refreshCurrent = forceRefresh && currentSymbols.contains(symbol);
        if (!cacheOnly && (!covered || refreshCurrent)) {
          final priceConfig = currentSymbols.contains(symbol)
              ? config
              : const IbkrAccountConfig();
          try {
            if (candleSync != null) {
              await candleSync(symbol, from, priceConfig);
            } else {
              await syncCandles(
                symbol,
                database: database,
                ibkrConfig: priceConfig,
                requiredFrom: from,
                repairGapFrom: missingDates.isEmpty
                    ? null
                    : missingDates.first.subtract(const Duration(days: 7)),
                forceRefresh: refreshCurrent,
              );
            }
          } catch (error, stack) {
            talker.handle(
              error,
              stack,
              'Failed to backfill portfolio prices: $symbol',
            );
          }
          stored = await readCandles(symbol);
        }
        candles[symbol] = stored;
      }),
    );
  }
  final trades = splitAdjustedTrades(
    positions: positions,
    trades: reportedTrades,
    candles: candles,
  );
  final rates = <DateTime, Map<String, double>>{};
  // A display-currency cost basis must use each purchase day's FX rate,
  // not the current spot rate applied to old USD purchase costs.
  final fxDates = {
    ...dates,
    for (final trade in trades)
      if (trade.quantity != 0) temporalFxDay(trade.tradeDate),
  };
  final currencies = {
    'USD',
    currency.currencyName ?? 'USD',
    if (performance != null) performance.currency.toUpperCase(),
    for (final position in positions) position.nativeCurrency.toUpperCase(),
    for (final series in candles.values)
      for (final candle in series)
        if (candle.rawCurrency != null)
          normalizedQuoteCurrency(candle.rawCurrency!),
  };
  final rateTables = <String, Map<DateTime, double>>{};
  for (final code in currencies.where((code) => code != 'USD')) {
    rateTables[code] = await loadTemporalRatesForDates(
      fxDates,
      code,
      cacheOnly: cacheOnly,
      rateLoader: rateLoader,
    );
  }
  for (final date in fxDates) {
    final day = temporalFxDay(date);
    rates[date] = {
      'USD': 1,
      for (final entry in rateTables.entries)
        if (entry.value[day] case final double rate) entry.key: rate,
    };
  }
  return PortfolioHistory(trades: trades, candles: candles, rates: rates);
}
