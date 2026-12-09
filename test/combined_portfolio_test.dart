import 'package:market_monk/database.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/combined_portfolio.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/portfolio_period_performance.dart';

void main() {
  final first = DateTime.utc(2026, 1, 5);
  final second = DateTime.utc(2026, 1, 6);

  test('return since a date counts later buys and sales', () {
    final result = holdingReturnSince(
      startValue: 100,
      currentValue: 60,
      laterTradeAmounts: [50, -80],
    )!;
    expect(result.gain, -10);
    expect(result.basis, 150);
  });

  test('sums staggered dates only while every account has coverage', () {
    final result = combinePortfolioSeries([
      [(date: first, value: 100.0), (date: second, value: 110.0)],
      [(date: second, value: 200.0)],
    ]);
    expect(result, [(date: second, value: 310.0)]);
    expect(combinePortfolioSeries([result, []]), isEmpty);
  });

  test('does not carry stale account values across missing history', () {
    final end = first.add(const Duration(days: 12));
    expect(
      combinePortfolioSeries([
        [(date: first, value: 100.0), (date: end, value: 120.0)],
        [
          (date: first.add(const Duration(days: 9)), value: 200.0),
          (date: end, value: 220.0),
        ],
      ]),
      [(date: end, value: 340.0)],
    );
  });

  IbkrPerformanceSeries performance({
    List<double> flows = const [20],
    List<double> returns = const [],
  }) =>
      IbkrPerformanceSeries(
        period: '1Y',
        measure: 'TWR',
        currency: 'NZD',
        startDate: first,
        startNav: 100,
        dates: [second],
        nav: [132],
        cashFlows: flows,
        returnDates: [second],
        returns: returns,
      );

  test('NAV and deposits use their own historical FX dates', () {
    final converted =
        historicalAccountSeries(performance(), {first: 2, second: 1.5});
    expect(converted.series, [
      (date: first, value: 50.0),
      (date: second, value: 88.0),
    ]);
    expect(converted.flows[second], closeTo(20 / 1.5, 1e-9));
    final result =
        combinedPeriodPerformance(converted.series, converted.flows)!;
    expect(result.gain, closeTo(88 - 50 - 20 / 1.5, 1e-9));
  });

  test('infers deposits from cumulative returns before converting FX', () {
    final converted = historicalAccountSeries(
      performance(flows: [], returns: [0.1]),
      {first: 2, second: 1.5},
    );
    expect(converted.flows[second], closeTo(20 / 1.5, 1e-9));
  });

  test('missing FX and unavailable flows cannot become zero returns', () {
    expect(
      () => historicalAccountSeries(performance(), {first: 2}),
      throwsStateError,
    );
    expect(
      () => historicalAccountSeries(
        performance(flows: []),
        {first: 2, second: 1.5},
      ),
      throwsStateError,
    );
  });

  test('manual purchases and sales use trade-date FX as external flows', () {
    Trade trade(int id, double quantity, DateTime date, double? rate) => Trade(
          id: id,
          symbol: 'TEST',
          name: 'Test',
          quantity: quantity,
          price: 100,
          tradeType: quantity > 0 ? 'open' : 'close',
          tradeDate: date,
          rawCurrency: 'NZD',
          usdRateAtTrade: rate,
          realizedPL: 0,
          commission: 0,
        );
    final flows = combinedHoldingFlows([
      trade(1, 2, first, 2),
      trade(2, -1, second, 1.5),
    ]);
    expect(flows[DateTime(2026, 1, 5)], 100);
    expect(flows[DateTime(2026, 1, 6)], closeTo(-100 / 1.5, 1e-9));
    final result = combinedPeriodPerformance(
      [
        (date: DateTime(2026, 1, 5), value: 100.0),
        (date: DateTime(2026, 1, 6), value: 50.0),
      ],
      flows,
    )!;
    expect(result.gain, closeTo(100 / 1.5 - 50, 1e-9));
    expect(
      combinedHoldingFlows([trade(3, 1, first, null)]).values.single,
      isNaN,
    );
  });

  test('internal transfers cancel after account currency conversion', () {
    final flows = combinePortfolioFlows([
      {second: -100},
      {second: 100},
    ]);
    final result = combinedPeriodPerformance(
      [
        (date: first, value: 1000.0),
        (date: second, value: 1100.0),
      ],
      flows,
    )!;
    expect(result.gain, 100);
    expect(result.percent, 10);
  });
  test('Combined graph remains profitable after cash withdrawals', () {
    final history = <String, List<CombinedPoint>>{
      'Main': [
        (date: first, value: 400000),
        (date: second, value: 330000),
      ],
      'Other': [
        (date: first, value: 100000),
        (date: second, value: 110000),
      ],
    };
    final withdrawals = <String, Map<DateTime, double>>{
      'Main': {second: -100000},
      'Other': {},
    };
    final timeline = combinePortfolioReturns(
      history,
      withdrawals,
      currentDate: second.add(const Duration(days: 1)),
      currentValue: 440000,
      currentPerformance: const PortfolioPeriodPerformance(40000, 400000),
    );
    expect(timeline.map((point) => point.value), [500000, 440000, 440000]);
    expect(timeline.map((point) => point.percent), [0, 10, 10]);
    expect(timeline.map((point) => point.gain), [0, 40000, 40000]);
    expect(
      cashFlowAdjustedCombinedValues(timeline).map((point) => point.value),
      [400000, 440000, 440000],
    );
    expect(timeline.last.value, 440000);
  });

  test('Combined graph does not draw across stale portfolio history', () {
    final farLater = first.add(const Duration(days: 20));
    final timeline = combinePortfolioReturns({
      'Main': [
        (date: first, value: 100),
        (date: farLater, value: 120),
      ],
      'Other': [
        (date: first, value: 100),
        (date: second, value: 110),
      ],
    }, {
      'Main': {},
      'Other': {},
    });
    expect(timeline.map((point) => point.date), [first, second]);
  });

  test('missing broker flows do not erase historical NAV values', () {
    final brokenFlows = performance(flows: [], returns: []);
    final values = historicalAccountValues(
      brokenFlows,
      {first: 2, second: 1.5},
    );
    expect(values, [
      (date: first, value: 50.0),
      (date: second, value: 88.0),
    ]);
    expect(
      () => historicalAccountSeries(brokenFlows, {
        first: 2,
        second: 1.5,
      }),
      throwsStateError,
    );
  });
}
