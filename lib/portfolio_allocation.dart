import 'package:market_monk/database.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/utils.dart';

IbkrAccountValue? ibkrCashBalanceForCache(IbkrPortfolioSnapshot snapshot) {
  final cash = snapshot.cashBalance;
  if (cash == null || cash.currency == 'USD') return cash;
  if (snapshot.netLiquidation?.currency != cash.currency) return cash;
  final rate = snapshot.usdExchangeRateInBase;
  if (rate == null) return cash;
  return IbkrAccountValue(value: cash.value / rate, currency: 'USD');
}

String formatCashAllocationPercent(double percent) =>
    percent.abs() < 1 ? percent.toStringAsFixed(2) : percent.toStringAsFixed(1);

double? ibkrCashValueUsd({
  required IbkrAccountValue? cashBalance,
  required IbkrAccountValue? netLiquidation,
  required double? netLiquidationUsd,
}) {
  if (cashBalance == null ||
      cashBalance.currency.isEmpty ||
      !cashBalance.value.isFinite) return null;
  if (cashBalance.currency == 'USD') return cashBalance.value;
  if (netLiquidation?.currency == cashBalance.currency &&
      netLiquidation!.value.isFinite &&
      netLiquidation.value > 0 &&
      netLiquidationUsd != null &&
      netLiquidationUsd.isFinite &&
      netLiquidationUsd > 0) {
    return cashBalance.value * netLiquidationUsd / netLiquidation.value;
  }
  final rate = allRatesFromUsd[cashBalance.currency];
  if (rate == null || !rate.isFinite || rate <= 0) return null;
  return cashBalance.value / rate;
}

class PortfolioAllocation {
  final String symbol;
  final String name;
  final double value;
  final bool isCash;

  const PortfolioAllocation(
    this.symbol,
    this.name,
    this.value, {
    this.isCash = false,
  });
}

Map<String, double> portfolioSharesAt({
  required List<Position> positions,
  required List<Trade> trades,
  required DateTime date,
}) {
  final shares = {
    for (final position in positions) position.symbol: position.netShares,
  };
  for (final trade in trades) {
    final day = DateTime(
      trade.tradeDate.year,
      trade.tradeDate.month,
      trade.tradeDate.day,
    );
    if (day.isAfter(date)) {
      shares[trade.symbol] = (shares[trade.symbol] ?? 0) - trade.quantity;
    }
  }
  return shares;
}

List<Trade> splitAdjustedTrades({
  required List<Position> positions,
  required List<Trade> trades,
  required Map<String, List<StoredCandle>> candles,
}) {
  final held = {
    for (final position in positions) position.symbol: position.netShares,
  };
  final bySymbol = <String, List<Trade>>{};
  for (final trade in trades) {
    bySymbol.putIfAbsent(trade.symbol, () => []).add(trade);
  }
  final replacements = <Trade, Trade>{};
  for (final entry in bySymbol.entries) {
    final adjusted = [
      for (final trade in entry.value)
        _splitAdjusted(trade, candles[entry.key] ?? const []),
    ];
    final total =
        adjusted.fold<double>(0, (sum, trade) => sum + trade.quantity);
    if ((total - (held[entry.key] ?? 0)).abs() >= 0.01) continue;
    for (var i = 0; i < adjusted.length; i++) {
      replacements[entry.value[i]] = adjusted[i];
    }
  }
  return [for (final trade in trades) replacements[trade] ?? trade];
}

Trade _splitAdjusted(Trade trade, List<StoredCandle> candles) {
  final day = DateTime(
    trade.tradeDate.year,
    trade.tradeDate.month,
    trade.tradeDate.day,
  );
  StoredCandle? candle;
  for (final item in candles) {
    if (!item.date.isAfter(day) &&
        (candle == null || item.date.isAfter(candle.date))) {
      candle = item;
    }
  }
  if (candle == null || day.difference(candle.date).inDays > 7) return trade;
  final raw = trade.rawCurrency ?? 'USD';
  if (normalizedQuoteCurrency(candle.rawCurrency ?? raw) !=
      normalizedQuoteCurrency(raw)) {
    return trade;
  }
  final close = candle.close / candleCentDivisor(candle);
  final price = trade.price / quoteUnitDivisor(raw);
  final ratio = price / close;
  if (!ratio.isFinite || ratio <= 0) return trade;
  final factor = switch (true) {
    _ when ratio >= 1.5 => ratio.roundToDouble(),
    _ when ratio <= 1 / 1.5 => 1 / (1 / ratio).roundToDouble(),
    _ => 1.0,
  };
  if (factor == 1 || (ratio / factor - 1).abs() > 0.25) return trade;
  return trade.splitBy(factor);
}

const _dustValueUsd = 10.0;
const _dustShares = 0.001;

List<PortfolioAllocation>? portfolioAllocationAt({
  required List<Position> positions,
  required List<Trade> trades,
  required Map<String, List<StoredCandle>> candles,
  required DateTime? date,
  double? cashValueUsd,
  double? historicalAccountValueUsd,
  Map<String, double>? currencyRates,
}) {
  if (date == null) {
    return [
      for (final position in positions)
        PortfolioAllocation(
          position.symbol,
          position.name,
          position.currentValue,
        ),
      if (cashValueUsd != null && cashValueUsd.isFinite && cashValueUsd > 0)
        PortfolioAllocation('CASH', 'Cash', cashValueUsd, isCash: true),
    ];
  }
  final shares =
      portfolioSharesAt(positions: positions, trades: trades, date: date);
  final names = {
    for (final trade in trades) trade.symbol: trade.name,
    for (final position in positions) position.symbol: position.name,
  };
  final allocations = <PortfolioAllocation>[];
  for (final entry in shares.entries) {
    if (entry.value.abs() <= 1e-6) continue;
    StoredCandle? baseline;
    for (final candle in candles[entry.key] ?? <StoredCandle>[]) {
      if (!candle.date.isAfter(date) &&
          (baseline == null || candle.date.isAfter(baseline.date)))
        baseline = candle;
    }
    if (baseline == null || date.difference(baseline.date).inDays > 7) {
      if (entry.value.abs() < _dustShares) continue;
      return null;
    }
    try {
      final currency = normalizedQuoteCurrency(
        baseline.rawCurrency ?? symbolCurrency(entry.key),
      );
      final rate = currencyRates == null
          ? requireUsdRate(currency)
          : currencyRates[currency];
      if (rate == null || !rate.isFinite || rate <= 0) return null;
      final price = baseline.close / candleCentDivisor(baseline) / rate;
      final value = entry.value * price;
      if (!value.isFinite) return null;
      if (value < 0) {
        if (value > -_dustValueUsd) continue;
        return null;
      }
      allocations.add(
        PortfolioAllocation(entry.key, names[entry.key] ?? entry.key, value),
      );
    } on StateError {
      return null;
    }
  }
  if (historicalAccountValueUsd != null) {
    if (!historicalAccountValueUsd.isFinite || historicalAccountValueUsd < 0) {
      return null;
    }
    final holdingsValue = allocations.fold<double>(
      0,
      (sum, holding) => sum + holding.value,
    );
    final cash = historicalAccountValueUsd - holdingsValue;
    // A broker's net liquidation value can be lower than its gross holdings:
    // a margin debit (or a small quote/NAV mismatch) is valid negative cash.
    // Preserve that debit instead of hiding the entire historical period.
    if (cash.abs() > 0.01) {
      allocations.add(PortfolioAllocation('CASH', 'Cash', cash, isCash: true));
    }
  }
  return allocations;
}
