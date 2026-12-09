import 'package:market_monk/database.dart';
import 'package:market_monk/market_data.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/portfolio_period_performance.dart';
import 'package:market_monk/portfolio_returns.dart';
import 'package:market_monk/temporal_currency_returns.dart';

typedef CombinedPoint = ({DateTime date, double value});
typedef CombinedReturnPoint = ({
  DateTime date,
  double percent,
  double value,
  double gain
});

List<CombinedReturnPoint> combinePortfolioReturns(
  Map<String, List<CombinedPoint>> histories,
  Map<String, Map<DateTime, double>> cashFlows, {
  DateTime? currentDate,
  double? currentValue,
  PortfolioPeriodPerformance? currentPerformance,
}) {
  if (histories.isEmpty || histories.values.any((history) => history.isEmpty)) {
    return [];
  }

  final ordered = {
    for (final entry in histories.entries)
      entry.key: List<CombinedPoint>.of(entry.value)
        ..sort((a, b) => a.date.compareTo(b.date)),
  };
  final dates = {
    for (final history in ordered.values) ...history.map((p) => p.date),
  }.toList()
    ..sort();
  final positions = {for (final name in ordered.keys) name: 0};
  final results = <CombinedReturnPoint>[];

  for (final date in dates) {
    var gain = 0.0;
    var basis = 0.0;
    var value = 0.0;
    var complete = true;
    var participating = 0;
    for (final entry in ordered.entries) {
      final history = entry.value;
      if (date.isBefore(history.first.date)) continue;
      var position = positions[entry.key]!;
      while (position + 1 < history.length &&
          !history[position + 1].date.isAfter(date)) {
        position++;
      }
      positions[entry.key] = position;
      final point = history[position];
      if (!point.value.isFinite || date.difference(point.date).inDays > 7) {
        complete = false;
        break;
      }
      final performance = point.date.isAtSameMomentAs(history.first.date)
          ? PortfolioPeriodPerformance(0, history.first.value)
          : portfolioPeriodPerformance(
              startingValue: history.first.value,
              endingValue: point.value,
              startDate: history.first.date,
              endDate: point.date,
              cashFlows: cashFlows[entry.key] ?? const {},
            );
      if (performance == null) {
        complete = false;
        break;
      }
      participating++;
      gain += performance.gain;
      basis += performance.basis;
      value += point.value;
    }
    if (complete &&
        participating > 0 &&
        gain.isFinite &&
        basis.isFinite &&
        basis > 0) {
      results.add(
        (
          date: date,
          percent: gain / basis * 100,
          value: value,
          gain: gain,
        ),
      );
    }
  }

  if (currentDate != null &&
      currentValue != null &&
      currentValue.isFinite &&
      currentPerformance != null &&
      currentPerformance.percent.isFinite &&
      (results.isEmpty || !currentDate.isBefore(results.last.date))) {
    final latest = (
      date: currentDate,
      percent: currentPerformance.percent,
      value: currentValue,
      gain: currentPerformance.gain,
    );
    if (results.isNotEmpty && results.last.date == currentDate) {
      results[results.length - 1] = latest;
    } else {
      results.add(latest);
    }
  }
  return results;
}

/// Portfolio value with net cash movements neutralized. Anchoring the last
/// value to the displayed balance preserves today's exact portfolio total.
List<CombinedPoint> cashFlowAdjustedCombinedValues(
  List<CombinedReturnPoint> timeline,
) {
  if (timeline.isEmpty) return [];
  final anchor = timeline.last;
  if (!anchor.value.isFinite || !anchor.gain.isFinite) return [];
  return [
    for (final point in timeline)
      if (point.gain.isFinite)
        (
          date: point.date,
          value: anchor.value + point.gain - anchor.gain,
        ),
  ];
}

List<CombinedPoint> combinePortfolioSeries(
  Iterable<List<CombinedPoint>> accounts,
) {
  final series = accounts.toList();
  if (series.isEmpty || series.any((points) => points.isEmpty)) return [];
  final ordered = [
    for (final points in series)
      List<CombinedPoint>.of(points)..sort((a, b) => a.date.compareTo(b.date)),
  ];
  final start =
      ordered.map((s) => s.first.date).reduce((a, b) => a.isAfter(b) ? a : b);
  final end =
      ordered.map((s) => s.last.date).reduce((a, b) => a.isBefore(b) ? a : b);
  final dates = {for (final s in ordered) ...s.map((p) => p.date)}.toList()
    ..sort();
  final indices = List<int>.filled(ordered.length, 0);
  final result = <CombinedPoint>[];
  for (final date in dates) {
    if (date.isBefore(start) || date.isAfter(end)) continue;
    var value = 0.0;
    var complete = true;
    for (var i = 0; i < ordered.length; i++) {
      final points = ordered[i];
      while (indices[i] + 1 < points.length &&
          !points[indices[i] + 1].date.isAfter(date)) {
        indices[i]++;
      }
      final point = points[indices[i]];
      if (!point.value.isFinite || date.difference(point.date).inDays > 7)
        complete = false;
      value += point.value;
    }
    if (complete) result.add((date: date, value: value));
  }
  return result;
}

Map<DateTime, double> combinePortfolioFlows(
  Iterable<Map<DateTime, double>> accounts,
) {
  final result = <DateTime, double>{};
  for (final flows in accounts) {
    for (final flow in flows.entries) {
      result.update(
        flow.key,
        (value) => value + flow.value,
        ifAbsent: () => flow.value,
      );
    }
  }
  return result;
}

/// NAV can be plotted even when a broker omits the cash flows required
/// for calculating money-weighted P/L. Currency conversion remains date-specific.
List<CombinedPoint> historicalAccountValues(
  IbkrPerformanceSeries performance,
  Map<DateTime, double> rates,
) {
  if (performance.dates.length != performance.nav.length) {
    throw StateError('Account history is incomplete');
  }
  double usd(double value, DateTime day) {
    final rate = performance.currency.toUpperCase() == 'USD'
        ? 1.0
        : rates[temporalFxDay(day)];
    if (rate == null || !rate.isFinite || rate <= 0 || !value.isFinite) {
      throw StateError('Historical exchange rate is unavailable');
    }
    return value / rate;
  }

  final points = <CombinedPoint>[];
  if (performance.startDate != null && performance.startNav != null) {
    points.add(
      (
        date: performance.startDate!,
        value: usd(performance.startNav!, performance.startDate!),
      ),
    );
  }
  for (var i = 0; i < performance.dates.length; i++) {
    final date = performance.dates[i];
    if (points.isNotEmpty && !date.isAfter(points.last.date)) {
      throw StateError('Account history dates are invalid');
    }
    points.add((date: date, value: usd(performance.nav[i], date)));
  }
  return points;
}

({List<CombinedPoint> series, Map<DateTime, double> flows})
    historicalAccountSeries(
  IbkrPerformanceSeries performance,
  Map<DateTime, double> rates,
) {
  if (performance.dates.length != performance.nav.length) {
    throw StateError('Account history is incomplete');
  }
  double convert(double value, DateTime date) {
    final rate = performance.currency.toUpperCase() == 'USD'
        ? 1.0
        : rates[temporalFxDay(date)];
    if (rate == null || !rate.isFinite || rate <= 0 || !value.isFinite) {
      throw StateError('Historical exchange rate is unavailable');
    }
    return value / rate;
  }

  final series = <CombinedPoint>[];
  final flows = <DateTime, double>{};
  if (performance.startDate != null && performance.startNav != null) {
    series.add(
      (
        date: performance.startDate!,
        value: convert(performance.startNav!, performance.startDate!)
      ),
    );
  }
  var previousNav = performance.startNav;
  var previousReturn = 0.0;
  for (var i = 0; i < performance.dates.length; i++) {
    final date = performance.dates[i];
    if (i > 0 && !date.isAfter(performance.dates[i - 1])) {
      throw StateError('Account history dates are invalid');
    }
    final nav = performance.nav[i];
    series.add((date: date, value: convert(nav, date)));
    double? flow;
    if (performance.cashFlows.length == performance.dates.length) {
      flow = performance.cashFlows[i];
    } else if (previousNav != null &&
        performance.returns.length == performance.nav.length &&
        performance.returnDates.length == performance.dates.length &&
        performance.returnDates[i] == date) {
      final factor = (1 + performance.returns[i]) / (1 + previousReturn);
      if (!factor.isFinite || factor <= 0)
        throw StateError('Account returns are invalid');
      flow = nav / factor - previousNav;
    }
    if (flow == null) throw StateError('Account cash flows are unavailable');
    flows.update(
      date,
      (value) => value + convert(flow!, date),
      ifAbsent: () => convert(flow!, date),
    );
    previousNav = nav;
    if (performance.returns.length == performance.nav.length)
      previousReturn = performance.returns[i];
  }
  return (series: series, flows: flows);
}

PortfolioPeriodPerformance? combinedPeriodPerformance(
  List<CombinedPoint> series,
  Map<DateTime, double> flows,
) =>
    series.length < 2
        ? null
        : portfolioPeriodPerformance(
            startingValue: series.first.value,
            endingValue: series.last.value,
            startDate: series.first.date,
            endDate: series.last.date,
            cashFlows: flows,
          );

PortfolioReturn? holdingReturnSince({
  required double startValue,
  required double currentValue,
  required Iterable<double> laterTradeAmounts,
}) {
  var net = 0.0;
  var bought = 0.0;
  for (final amount in laterTradeAmounts) {
    net += amount;
    if (amount > 0) bought += amount;
  }
  final gain = currentValue - startValue - net;
  final basis = startValue + bought;
  if (!gain.isFinite || !basis.isFinite || basis <= 0) return null;
  return PortfolioReturn(gain, basis);
}

Map<DateTime, double> combinedHoldingFlows(Iterable<Trade> trades) {
  final flows = <DateTime, double>{};
  for (final trade in trades) {
    if (trade.quantity == 0) continue;
    final price = verifiedTradeAmountUsd(trade, trade.price);
    final date = DateTime(
      trade.tradeDate.year,
      trade.tradeDate.month,
      trade.tradeDate.day,
    );
    final value = price == null ? double.nan : trade.quantity * price;
    flows.update(date, (old) => old + value, ifAbsent: () => value);
  }
  return flows;
}
