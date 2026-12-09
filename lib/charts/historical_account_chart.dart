part of '../charts_page.dart';

extension _HistoricalAccountChart on ChartsPageState {
  HistoricalValuationBook? get _valuationBook {
    final code = currency.currencyName ?? 'USD';
    if (code != 'USD' && code != 'NZD') return null;
    final spot = allRatesFromUsd[code];
    if (spot == null || !spot.isFinite || spot <= 0) return null;
    return HistoricalValuationBook.loaded;
  }

  HistoricalAccountValuations? _historicalAccount(
    AccountManager manager,
    String name,
  ) =>
      HistoricalValuationBook.loaded
          ?.accountFor(manager.profileIdForAccount(name));

  bool _closedChartOverlaps(HistoricalAccountValuations account) =>
      !_usesIntraday &&
      account.overlaps(_valuationStart, _customChartRange?.$2);

  String get _valuationCurrency => currency.currencyName ?? 'USD';
  double get _valuationSpot => allRatesFromUsd[_valuationCurrency]!;
  DateTime get _valuationStart {
    final now = DateTime.now();
    return _customChartRange?.$1 ??
        (days > 0
            ? DateTime(now.year, now.month, now.day - days + 1)
            : DateTime(now.year - years, now.month - months, now.day));
  }

  List<HistoricalValuation> _valuationAccountPoints(
    AccountManager manager,
    String name,
  ) {
    final book = _valuationBook;
    final account = book?.accountFor(manager.profileIdForAccount(name));
    if (book == null || account == null) return [];
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final rate = allRatesFromUsd['NZD'];
    final hasRate = rate != null && rate.isFinite && rate > 0;
    if (account.closed) {
      final last = account.points.last;
      if (!hasRate || !today.isAfter(last.date) || last.usd == 0) {
        return account.points;
      }
      return [
        ...account.points,
        HistoricalValuation(today, last.usd, last.usd * rate, 0, 0),
      ];
    }
    final result = List<HistoricalValuation>.of(account.points);
    final official = manager.ibkrPerformanceCacheFor(name, '1Y');
    // Official broker NAV stays in its source currency; never apply current
    // exchange rates to historical deposits.
    if (official != null &&
        official.currency == 'NZD' &&
        official.dates.length == official.nav.length &&
        official.cashFlows.length == official.dates.length) {
      for (var i = 0; i < official.dates.length; i++) {
        final date = official.dates[i];
        final day = DateTime(date.year, date.month, date.day);
        if (!day.isAfter(result.last.date)) continue;
        final rate =
            readCachedTemporalRates([day], 'NZD')[temporalFxDay(day)] ??
                (day == today ? allRatesFromUsd['NZD'] : null);
        if (rate == null) continue;
        final nav = official.nav[i];
        final flow = official.cashFlows[i];
        result
            .add(HistoricalValuation(day, nav / rate, nav, flow / rate, flow));
      }
    }
    final series = _portfolioSeriesByAccount[name] ?? const <_DateValue>[];
    final cached = manager.portfolioCacheFor(name);
    final broker = manager.ibkrConfigFor(name).enabled;
    if (!broker) _addPricedDays(result, account, name, series, today);
    final current = _accountSummaryValueUsd(manager, name, series);
    final hasCurrent =
        broker ? cached != null : _localValuesUsd.containsKey(name);
    if (hasCurrent &&
        current != null &&
        current.isFinite &&
        hasRate &&
        !today.isBefore(result.last.date)) {
      final usd = current + account.liveOffsetUsd;
      final native = cached?.netLiquidation;
      final nzd = native?.currency == 'NZD' && account.liveOffsetUsd == 0
          ? native!.value + (_manualChartCashBalances[name] ?? 0) * rate
          : usd * rate;
      final previous = result.last;
      if (previous.date == today) {
        result[result.length - 1] = HistoricalValuation(
          today,
          usd,
          nzd,
          previous.flowUsd,
          previous.flowNzd,
        );
      } else {
        final flow = _flowBetween(name, previous.date, today);
        result.add(HistoricalValuation(today, usd, nzd, flow, flow * rate));
      }
    }
    return result;
  }

  void _addPricedDays(
    List<HistoricalValuation> result,
    HistoricalAccountValuations account,
    String name,
    List<_DateValue> series,
    DateTime today,
  ) {
    for (final point in series) {
      final day = DateTime(point.date.year, point.date.month, point.date.day);
      if (!day.isAfter(result.last.date) || !day.isBefore(today)) continue;
      final rate = readCachedTemporalRates([day], 'NZD')[temporalFxDay(day)];
      if (rate == null) continue;
      final usd = point.value + account.liveOffsetUsd;
      final flow = _flowBetween(name, result.last.date, day);
      result.add(
        HistoricalValuation(day, usd, usd * rate, flow, flow * rate),
      );
    }
  }

  double _flowBetween(String name, DateTime after, DateTime through) {
    var total = 0.0;
    for (final entry
        in (_portfolioCashFlowsByAccount[name] ?? const {}).entries) {
      final day = DateTime(entry.key.year, entry.key.month, entry.key.day);
      if (day.isAfter(after) && !day.isAfter(through) && entry.value.isFinite) {
        total += entry.value;
      }
    }
    return total;
  }

  List<HistoricalValuation> _valuationCombinedPoints(AccountManager manager) {
    final book = _valuationBook;
    if (book == null || manager.visibleAccounts.isEmpty) return [];
    final names = manager.visibleAccounts;
    if (names.any(
      (name) => book.accountFor(manager.profileIdForAccount(name)) == null,
    )) {
      return [];
    }
    final accounts = {
      for (final name in names) name: _valuationAccountPoints(manager, name),
    };
    final allAccounts = names.length == book.accountCount;
    final result = allAccounts
        ? List<HistoricalValuation>.of(book.combined)
        : <HistoricalValuation>[];
    final dates = {
      for (final points in accounts.values)
        for (final point in points)
          if (!allAccounts || point.date.isAfter(book.asOf)) point.date,
    }.toList()
      ..sort();
    final indices = {for (final name in names) name: 0};
    for (final date in dates) {
      var usd = 0.0;
      var nzd = 0.0;
      var flowUsd = 0.0;
      var flowNzd = 0.0;
      for (final entry in accounts.entries) {
        final points = entry.value;
        if (points.isEmpty || date.isBefore(points.first.date)) continue;
        var index = indices[entry.key]!;
        while (index + 1 < points.length &&
            !points[index + 1].date.isAfter(date)) {
          index++;
        }
        indices[entry.key] = index;
        final point = points[index];
        usd += point.usd;
        nzd += point.nzd;
        if (point.date == date) {
          flowUsd += point.flowUsd;
          flowNzd += point.flowNzd;
        }
      }
      result.add(HistoricalValuation(date, usd, nzd, flowUsd, flowNzd));
    }
    return result;
  }

  List<HistoricalReturn> _valuationTimeline(
    List<HistoricalValuation> points, {
    bool lifetime = false,
    bool grossCapital = true,
  }) {
    if (points.isEmpty) return [];
    return historicalReturns(
      points,
      _valuationCurrency,
      start: lifetime ? null : _valuationStart,
      end: _customChartRange?.$2,
      grossCapital: grossCapital,
    );
  }

  PortfolioPeriodPerformance? _valuationPerformance(
    List<HistoricalValuation> points, {
    bool lifetime = false,
    bool grossCapital = true,
  }) =>
      historicalPerformance(
        points,
        _valuationCurrency,
        _valuationSpot,
        start: lifetime ? null : _valuationStart,
        end: _customChartRange?.$2,
        grossCapital: grossCapital,
      );

  List<_DateValue> _valuationChartPoints(List<HistoricalValuation> points) {
    return [
      for (final point in points)
        if (!point.date.isBefore(_valuationStart) &&
            (_customChartRange == null ||
                !point.date.isAfter(_customChartRange!.$2)))
          _DateValue(
            point.date,
            point.value(_valuationCurrency) / _valuationSpot,
          ),
    ];
  }
}
