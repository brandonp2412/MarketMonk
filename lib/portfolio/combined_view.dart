part of '../portfolio_page.dart';

class _CombinedAccount {
  final PortfolioHistory history;
  final IbkrPerformanceSeries? performance;
  final List<CombinedPoint> series;
  final Map<DateTime, double> flows;
  final PortfolioReturn? openReturn;
  final Map<DateTime, double> displayRates;
  final CashValuation manualCash;

  const _CombinedAccount(
    this.history,
    this.performance,
    this.series,
    this.flows,
    this.openReturn,
    this.displayRates,
    this.manualCash,
  );
}

class _CombinedPortfolioView extends StatefulWidget {
  final PortfolioPageState owner;

  const _CombinedPortfolioView({required this.owner});

  @override
  State<_CombinedPortfolioView> createState() => _CombinedPortfolioViewState();
}

class _CombinedPortfolioViewState extends State<_CombinedPortfolioView> {
  String? _loadKey;
  Future<List<_LoadedPortfolio>>? _current;
  Future<List<_CombinedAccount>>? _history;
  String? _selectedSymbol;
  int _period = 0;
  bool _loadedInactive = false;
  final _allocationScroll = ScrollController();

  @override
  void dispose() {
    _allocationScroll.dispose();
    super.dispose();
  }

  Future<_LoadedPortfolio> _loadCurrent(
    String name,
    IbkrAccountConfig config,
  ) async {
    final owner = widget.owner;
    final trades = await profileDataRepository.readTradesForAccount(name);
    if (!mounted) throw StateError('Portfolio closed');
    final cash = await cashRepository.readAccount(name);
    await Future.wait(
      cash.map((holding) => ensureCashSpotRate(holding.currency)),
    );
    final current =
        await owner._loadPortfolio(name, trades, config, refreshIfStale: true);
    return _LoadedPortfolio(
      positions: current.positions,
      netLiquidation: current.netLiquidation,
      netLiquidationUsd: current.netLiquidationUsd,
      cashBalance: current.cashBalance,
      cashUsd: current.cashUsd,
      asOfDate: current.asOfDate,
      manualCash: cash,
    );
  }

  Future<_CombinedAccount> _loadHistory(
    AccountManager accounts,
    String name,
    IbkrAccountConfig config,
    _LoadedPortfolio portfolio,
    String code,
  ) async {
    final owner = widget.owner;
    final rateLoader = owner.widget._historyRateLoader;
    await owner._loadIbkrCashOutPerformance(name, config);
    final today = DateTime.now();
    final history = await loadPortfolioHistory(
      accounts: accounts,
      accountName: name,
      positions: portfolio.positions,
      database: marketDataDatabase,
      valuationDates: [
        for (var fortnight = 1; fortnight <= 26; fortnight++)
          portfolioReturnCutoff(-fortnight - 1, today)!,
      ],
      tradeLoader: owner.widget._historyTradeLoader,
      candleSync: owner.widget._historyCandleSync,
      rateLoader: rateLoader,
    ).catchError((Object error, StackTrace stack) {
      talker.handle(error, stack, 'Combined history unavailable for $name');
      return const PortfolioHistory(trades: [], candles: {}, rates: {});
    });
    final performance =
        config.enabled ? accounts.ibkrPerformanceCacheFor(name, '1Y') : null;
    var series = <CombinedPoint>[];
    var flows = <DateTime, double>{};
    final dates = {
      ...history.rates.keys,
      if (performance?.startDate != null) performance!.startDate!,
      ...?performance?.dates,
    };
    final displayRates = await loadTemporalRatesForDates(
      dates,
      code,
      rateLoader: rateLoader,
    );
    if (performance != null) {
      final dates = [
        if (performance.startDate != null) performance.startDate!,
        ...performance.dates,
      ];
      final rates = await loadTemporalRatesForDates(
        dates,
        performance.currency,
        rateLoader: rateLoader,
      );
      try {
        ({List<CombinedPoint> series, Map<DateTime, double> flows})? converted;
        try {
          converted = historicalAccountSeries(performance, rates);
        } on StateError {
          converted = null;
        }
        double display(double value, DateTime date) {
          final rate = displayRates[temporalFxDay(date)];
          if (rate == null)
            throw StateError('Historical exchange rate is unavailable');
          return value * rate;
        }

        series = [
          for (final point in converted?.series ?? <CombinedPoint>[])
            (
              date: temporalFxDay(point.date),
              value: display(point.value, point.date)
            ),
        ];
        flows = {
          for (final flow
              in converted?.flows.entries ?? <MapEntry<DateTime, double>>[])
            temporalFxDay(flow.key): display(flow.value, flow.key),
        };
      } catch (error) {
        talker.warning('Combined history unavailable for $name: $error');
      }
    } else {
      final ordered = history.rates.keys.toList()..sort();
      for (final date in ordered) {
        final items =
            history.allocationAt(positions: portfolio.positions, date: date);
        final rate = displayRates[temporalFxDay(date)];
        if (items == null || rate == null) continue;
        series.add(
          (
            date: temporalFxDay(date),
            value: items.fold<double>(0, (sum, item) => sum + item.value) * rate
          ),
        );
      }
      for (final trade in history.trades) {
        final rate = displayRates[temporalFxDay(trade.tradeDate)];
        if (rate == null) {
          series = [];
          break;
        }
        final date = temporalFxDay(trade.tradeDate);
        final value =
            trade.quantity * tradeAmountUsd(trade, trade.price) * rate;
        flows.update(date, (old) => old + value, ifAbsent: () => value);
      }
    }
    final now = DateTime.now();
    final cashDates = cashPortfolioDates(portfolio.manualCash, now)
        .map(temporalFxDay)
        .toSet();
    final manualCash = await CashValuation.load(
      portfolio.manualCash,
      {...dates, ...cashDates},
      rateLoader: rateLoader,
      now: now,
      extraCurrencies: portfolio.manualCash.isEmpty ? [] : [code],
    );
    if (portfolio.manualCash.isNotEmpty) {
      final withCash = manualCash.valuesWithCash(
        {for (final point in series) point.date: point.value},
        {
          ...cashDates,
          temporalFxDay(now),
          if (manualCash.inception case final date?) temporalFxDay(date),
        },
        cashOnly: !config.enabled &&
            portfolio.positions.isEmpty &&
            history.trades.isEmpty,
        displayCurrency: code,
      );
      series = [
        for (final entry in withCash.entries)
          (date: entry.key, value: entry.value),
      ];
      for (final entry in manualCash.flowsUsd().entries) {
        final date = temporalFxDay(entry.key);
        final value = entry.value * (manualCash.rate(code, date) ?? double.nan);
        flows.update(date, (sum) => sum + value, ifAbsent: () => value);
      }
    }
    var gain = 0.0;
    var basis = 0.0;
    var complete = true;
    for (final position in portfolio.positions) {
      final value = temporalOpenHoldingReturn(
        position: position,
        trades:
            history.trades.where((t) => t.symbol == position.symbol).toList(),
        displayCurrency: code,
        ratesByDate: displayRates,
      );
      if (value == null) {
        complete = false;
        break;
      }
      gain += value.gain;
      basis += value.basis;
    }
    if (performance != null && portfolio.netLiquidation != null) {
      try {
        final pnl =
            calculateIbkrCashOutPnl(performance, portfolio.netLiquidation!);
        final nativeRate = requireUsdRate(performance.currency);
        gain = pnl.profitLoss / nativeRate;
        basis = pnl.netContributions / nativeRate;
        complete = basis >= 0 && basis.isFinite && gain.isFinite;
      } on StateError {
        // The broker may supply only a partial performance range.
      }
    }
    final cashReturn = portfolio.manualCash.isEmpty
        ? const PortfolioPeriodPerformance(0, 0)
        : manualCash.performanceAt(now, code);
    return _CombinedAccount(
      history,
      performance,
      series,
      flows,
      complete && cashReturn != null
          ? PortfolioReturn(
              gain + cashReturn.gain / requireUsdRate(code),
              basis + cashReturn.basis / requireUsdRate(code),
            )
          : null,
      displayRates,
      manualCash,
    );
  }

  @override
  Widget build(BuildContext context) {
    final accounts = context.watch<AccountManager>();
    final settings = context.watch<SettingsState>();
    final names = accounts.visibleAccounts;
    final key =
        '${names.map((name) => '$name:${accounts.ibkrConfigFor(name).hashCode}').join('|')}:${accounts.ibkrRefreshVersion}:${settings.tradesVersion}:${settings.displayCurrency}';
    final active = widget.owner.widget.isActive;
    if (_loadKey != key || (_loadedInactive && active)) {
      _loadKey = key;
      _loadedInactive = !active;
      final configs = names.map(accounts.ibkrConfigFor).toList();
      final current = Future.wait(
        [
          for (var i = 0; i < names.length; i++)
            _loadCurrent(names[i], configs[i]),
        ],
        eagerError: true,
      );
      _current = current;
      final code = settings.displayCurrency;
      _history = current.then((portfolios) async {
        if (!mounted || _loadKey != key) return <_CombinedAccount>[];
        return Future.wait([
          for (var i = 0; i < names.length; i++)
            _loadHistory(accounts, names[i], configs[i], portfolios[i], code),
        ]);
      });
    }
    return FutureBuilder<List<_CombinedAccount>>(
      future: _history,
      builder: (context, historySnapshot) =>
          FutureBuilder<List<_LoadedPortfolio>>(
        future: _current,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return Scaffold(
              body: _buildPortfolio(
                rows: const [],
                periods: const [0],
                period: 0,
                cutoff: null,
                historyPending: true,
                loading: true,
                accountCount: names.length,
                total: null,
                cash: null,
                gain: null,
                gainPct: double.nan,
              ),
            );
          }
          if (snapshot.hasError || snapshot.data!.isEmpty) {
            return _UnavailablePortfolio(
              profile: 'Combined',
              onRefresh: _refresh,
              child: Center(
                child: Text(
                  snapshot.hasError
                      ? 'Couldn’t load portfolio'
                      : 'No visible accounts',
                ),
              ),
            );
          }
          final portfolios = snapshot.data!;
          final data = historySnapshot.connectionState == ConnectionState.done
              ? historySnapshot.data ?? <_CombinedAccount>[]
              : <_CombinedAccount>[];
          final historyPending =
              historySnapshot.connectionState != ConnectionState.done;
          final book = HistoricalValuationBook.loaded;
          final code = settings.displayCurrency;
          final recorded = book != null &&
                  (code == 'USD' || code == 'NZD') &&
                  names.length == book.accountCount &&
                  names.every(
                    (name) =>
                        book.accountFor(accounts.profileIdForAccount(name)) !=
                        null,
                  )
              ? book.combined
              : const <HistoricalValuation>[];
          final combined = recorded.isNotEmpty
              ? recorded
                  .map(
                    (p) => (date: temporalFxDay(p.date), value: p.value(code)),
                  )
                  .toList()
              : combinePortfolioSeries(data.map((a) => a.series));
          final periods = portfolioFortnightlyPeriods(
            DateTime.now(),
            combined.firstOrNull?.date,
          );
          final period = periods.contains(_period) ? _period : 0;
          final cutoff = portfolioReturnCutoff(period, DateTime.now());
          final allocations = <String, PortfolioAllocation>{};
          final changes = <String, PortfolioReturn>{};
          final unknownChanges = <String>{};
          void addChange(String symbol, PortfolioReturn? change) {
            if (change == null) {
              unknownChanges.add(symbol);
              return;
            }
            final previous = changes[symbol];
            changes[symbol] = PortfolioReturn(
              change.gain + (previous?.gain ?? 0),
              change.basis + (previous?.basis ?? 0),
            );
          }

          double? total = 0;
          double? cash = 0;
          double? gain = 0;
          double? basis = 0;
          var completeAllocations = true;
          final spot = requireUsdRate(settings.displayCurrency);
          for (var i = 0; i < portfolios.length; i++) {
            final portfolio = portfolios[i];
            final account = data.isEmpty ? null : data[i];
            final dateForCash = cutoff ?? DateTime.now();
            final manualCash = account?.manualCash ??
                CashValuation(portfolio.manualCash, const {}, dateForCash);
            final manualUsd = manualCash.valueUsd(dateForCash);
            final manualRate = portfolio.manualCash.isEmpty
                ? spot
                : manualCash.rate(settings.displayCurrency, dateForCash);
            if (manualUsd == null || manualRate == null) {
              completeAllocations = false;
            } else {
              for (final item in manualCash.allocationAt(dateForCash)) {
                allocations[item.symbol] = PortfolioAllocation(
                  item.symbol,
                  item.name,
                  item.value * manualRate / spot,
                  isCash: true,
                );
              }
            }
            final cashUsd = portfolio.cashUsd ??
                ibkrCashValueUsd(
                  cashBalance: portfolio.cashBalance,
                  netLiquidation: portfolio.netLiquidation,
                  netLiquidationUsd: portfolio.netLiquidationUsd,
                );
            final record = recorded.isNotEmpty && portfolio.manualCash.isEmpty
                ? book!.accountFor(accounts.profileIdForAccount(names[i]))
                : null;
            final point = cutoff == null ? null : record?.valuationAt(cutoff);
            final notYetOpen = cutoff != null &&
                (record != null && record.points.first.date.isAfter(cutoff) ||
                    _openedAfter(account?.performance, cutoff));
            final unlisted = record == null || point != null
                ? 0.0
                : _unlistedCashUsd(record, portfolio);
            final items = _itemsAt(
              portfolio: portfolio,
              account: account,
              cutoff: cutoff,
              cashUsd: cashUsd,
              recordedValue: point?.value(code),
              notYetOpen: notYetOpen,
            );
            if (cutoff == null &&
                items != null &&
                cashUsd != null &&
                cashUsd < 0 &&
                !items.any((item) => item.isCash)) {
              items.add(
                PortfolioAllocation('CASH', 'Cash', cashUsd, isCash: true),
              );
            }
            if (items != null && !notYetOpen && unlisted.abs() > 0.005) {
              items.add(
                PortfolioAllocation('CASH', 'Cash', unlisted, isCash: true),
              );
            }
            if (items == null) {
              total = null;
              completeAllocations = false;
            } else {
              final index = cutoff == null ||
                      point != null ||
                      account?.performance == null
                  ? null
                  : accountNetAssetValueIndexAt(account!.performance!, cutoff);
              final date =
                  index == null ? cutoff : account!.performance!.dates[index];
              final rate = date == null
                  ? spot
                  : account?.displayRates[temporalFxDay(date)];
              if (rate == null && items.isNotEmpty) completeAllocations = false;
              for (final item in items) {
                if (rate == null) continue;
                final value = item.value * rate / spot;
                final previous = allocations[item.symbol];
                allocations[item.symbol] = PortfolioAllocation(
                  item.symbol,
                  item.name,
                  value + (previous?.value ?? 0),
                  isCash: item.isCash,
                );
              }
              if (account != null) {
                for (final item in items.where((item) => !item.isCash)) {
                  addChange(
                    item.symbol,
                    _holdingChange(
                      item: item,
                      portfolio: portfolio,
                      account: account,
                      date: date,
                      code: code,
                      spot: spot,
                    ),
                  );
                }
              }
            }
            if (cutoff == null) {
              final nav = _accountValueUsd(portfolio, code, spot);
              final holdings = portfolio.positions
                  .fold<double>(0, (sum, p) => sum + p.currentValue);
              if ((portfolio.netLiquidation != null && nav == null) ||
                  manualUsd == null) {
                total = null;
              } else if (total != null) {
                total +=
                    (nav ?? holdings + (cashUsd ?? 0)) + manualUsd + unlisted;
              }
              if ((portfolio.cashBalance != null && cashUsd == null) ||
                  manualUsd == null) {
                cash = null;
              } else if (cash != null) {
                cash += (cashUsd ?? 0) + manualUsd + unlisted;
              }
              final value = account?.openReturn;
              if (value == null) {
                gain = null;
                basis = null;
              } else {
                gain = gain == null ? null : gain + value.gain;
                basis = basis == null ? null : basis + value.basis;
              }
            }
          }
          if (cutoff != null) {
            final historical = [
              for (final p in combined)
                if (!p.date.isAfter(temporalFxDay(cutoff))) p,
            ];
            final rate = requireUsdRate(settings.displayCurrency);
            total = !completeAllocations
                ? null
                : allocations.values
                    .fold<double>(0, (sum, item) => sum + item.value);
            cash = completeAllocations
                ? allocations.values
                    .where((item) => item.isCash)
                    .fold<double>(0, (sum, item) => sum + item.value)
                : null;
            final recent = historical.isNotEmpty &&
                cutoff.difference(historical.last.date).inDays <= 7;
            final performance =
                !recent || InvestmentAccounting.combinedAccountingIncomplete
                    ? null
                    : combinedPeriodPerformance(
                        historical,
                        combinePortfolioFlows(data.map((a) => a.flows)),
                      );
            final audited = recorded.isEmpty
                ? null
                : historicalPerformance(recorded, code, rate, end: cutoff);
            if (audited != null &&
                recent &&
                !cutoff.isAfter(recorded.last.date)) {
              total = historical.last.value / rate;
            }
            gain = audited?.gain ??
                (performance == null ? null : performance.gain / rate);
            basis = audited?.basis ??
                (performance == null ? null : performance.basis / rate);
          }
          final pastRecord = recorded.isNotEmpty &&
              (cutoff == null || cutoff.isAfter(recorded.last.date));
          if (pastRecord && total != null) {
            final recordedPerformance =
                historicalPerformance(recorded, code, spot);
            final last = recorded.last;
            // Extend the audited result only with source-backed subsequent cash flows.
            final nextFlows = <DateTime, double>{};
            var verified = true;
            for (var i = 0; i < names.length; i++) {
              final profile =
                  book!.accountFor(accounts.profileIdForAccount(names[i]))!;
              if (profile.closed) continue;
              final account = data.isEmpty ? null : data[i];
              if (account == null) {
                verified = false;
                break;
              }
              if (accounts.ibkrConfigFor(names[i]).enabled &&
                  account.performance == null) {
                verified = false;
                break;
              }
              if (!accounts.ibkrConfigFor(names[i]).enabled &&
                  account.history.trades.any(
                    (t) => temporalFxDay(t.tradeDate)
                        .isAfter(temporalFxDay(last.date)),
                  )) {
                verified = false;
                break;
              }
              for (final entry in account.flows.entries) {
                final day = temporalFxDay(entry.key);
                if (day.isAfter(temporalFxDay(last.date)) &&
                    (cutoff == null || !day.isAfter(temporalFxDay(cutoff)))) {
                  nextFlows.update(
                    day,
                    (v) => v + entry.value / spot,
                    ifAbsent: () => entry.value / spot,
                  );
                }
              }
            }
            if (recordedPerformance != null &&
                verified &&
                nextFlows.values.every((v) => v.isFinite)) {
              final flow =
                  nextFlows.values.fold<double>(0, (sum, v) => sum + v);
              gain = recordedPerformance.gain +
                  total -
                  last.value(code) / spot -
                  flow;
              basis = recordedPerformance.basis +
                  nextFlows.values
                      .where((v) => v > 0)
                      .fold<double>(0, (sum, v) => sum + v);
            }
          }
          final rows = (completeAllocations
                  ? allocations.values
                  : <PortfolioAllocation>[])
              .toList()
            ..sort((a, b) => b.value.compareTo(a.value));
          return Scaffold(
            body: _buildPortfolio(
              rows: rows,
              changes: {
                for (final entry in changes.entries)
                  if (!unknownChanges.contains(entry.key))
                    entry.key: entry.value,
              },
              periods: periods,
              period: period,
              cutoff: cutoff,
              historyPending: historyPending,
              accountCount: names.length,
              total: total,
              cash: cash,
              gain: gain,
              gainPct: gain != null && basis != null && basis > 0
                  ? gain / basis * 100
                  : double.nan,
            ),
          );
        },
      ),
    );
  }

  double? _accountValueUsd(
    _LoadedPortfolio portfolio,
    String code,
    double spot,
  ) {
    final native = portfolio.netLiquidation;
    if (native == null) return portfolio.netLiquidationUsd;
    if (native.currency == code) return native.value / spot;
    return portfolio.netLiquidationUsd ??
        native.value / requireUsdRate(native.currency);
  }

  double _unlistedCashUsd(
    HistoricalAccountValuations record,
    _LoadedPortfolio portfolio,
  ) {
    if (!record.closed) return record.liveOffsetUsd;
    return portfolio.positions.isEmpty ? record.points.last.usd : 0;
  }

  bool _openedAfter(IbkrPerformanceSeries? performance, DateTime date) {
    final inception = portfolioInception(performance);
    return inception != null &&
        temporalFxDay(date).isBefore(temporalFxDay(inception));
  }

  List<PortfolioAllocation>? _itemsAt({
    required _LoadedPortfolio portfolio,
    required _CombinedAccount? account,
    required DateTime? cutoff,
    required double? cashUsd,
    required double? recordedValue,
    required bool notYetOpen,
  }) {
    if (cutoff == null) {
      return portfolioAllocationAt(
        positions: portfolio.positions,
        cashValueUsd: cashUsd,
        trades: const [],
        candles: const {},
        date: null,
      );
    }
    if (account == null) return null;
    if (notYetOpen) return [];
    if (recordedValue == null) {
      return account.history.allocationAt(
        positions: portfolio.positions,
        date: cutoff,
        performance: account.performance,
        currentCashUsd: cashUsd,
      );
    }
    final rate = account.displayRates[temporalFxDay(cutoff)];
    if (rate == null) return null;
    return account.history.allocationAt(
      positions: portfolio.positions,
      date: cutoff,
      accountValueUsd: recordedValue / rate,
    );
  }

  PortfolioReturn? _holdingChange({
    required PortfolioAllocation item,
    required _LoadedPortfolio portfolio,
    required _CombinedAccount account,
    required DateTime? date,
    required String code,
    required double spot,
  }) {
    final position = portfolio.positions
        .where((position) => position.symbol == item.symbol)
        .firstOrNull;
    final trades = account.history.trades
        .where((trade) => trade.symbol == item.symbol)
        .toList();
    if (date == null) {
      if (position == null) return null;
      return temporalOpenHoldingReturn(
            position: position,
            trades: trades,
            displayCurrency: code,
            ratesByDate: account.displayRates,
          ) ??
          PortfolioReturn(position.unrealizedPL, position.costBasis);
    }
    final startRate = account.displayRates[temporalFxDay(date)];
    if (startRate == null) return null;
    final amounts = <double>[];
    for (final trade in trades) {
      final day = temporalFxDay(trade.tradeDate);
      if (!day.isAfter(temporalFxDay(date))) continue;
      final price = verifiedTradeAmountUsd(trade, trade.price);
      final rate = account.displayRates[day];
      if (price == null || rate == null) return null;
      amounts.add(trade.quantity * price * rate / spot);
    }
    return holdingReturnSince(
      startValue: item.value * startRate / spot,
      currentValue: position?.currentValue ?? 0,
      laterTradeAmounts: amounts,
    );
  }

  Future<void> _refresh() async {
    setState(() => _loadKey = null);
    await WidgetsBinding.instance.endOfFrame;
    try {
      await _current;
    } catch (_) {}
  }

  Widget _refreshButton() => IconButton(
        tooltip: context.l10n.text('Refresh'),
        onPressed: () => setState(() => _loadKey = null),
        icon: const Icon(Icons.refresh_rounded),
      );

  Widget _buildPortfolio({
    required List<PortfolioAllocation> rows,
    Map<String, PortfolioReturn> changes = const {},
    required List<int> periods,
    required int period,
    required DateTime? cutoff,
    required bool historyPending,
    bool loading = false,
    required int accountCount,
    required double? total,
    required double? cash,
    required double? gain,
    required double gainPct,
  }) {
    final desktop = isDesktopLayout(context);
    final theme = Theme.of(context);
    final now = DateTime.now();
    final label =
        cutoff == null ? 'Total value' : DateFormat.yMMMd().format(cutoff);
    final totalText = total == null ? 'Unavailable' : fmtCurrency(total);
    final displayTotal = loading ? '—' : totalText;
    final subtitle = '$accountCount accounts · Read only';
    final cashText = cash == null ? 'Unavailable' : fmtCurrency(cash);
    final cashLabel = loading ? 'Cash: —' : 'Cash: $cashText';
    final picker = PortfolioPeriodPicker(
      loading: historyPending,
      labels: [
        for (final value in periods)
          switch (value) {
            0 => 'Now',
            -1 => 'Inception',
            _ => '${(-value - 1) * 2}W',
          },
      ],
      dates: [for (final value in periods) portfolioReturnCutoff(value, now)],
      value: periods.indexOf(period),
      onChanged: (index) => setState(() {
        _period = periods[index];
        _selectedSymbol = null;
      }),
    );
    final colors = widget.owner._buildColors(context, [
      for (final row in rows) row.symbol,
    ]);
    final selected = rows.indexWhere((row) => row.symbol == _selectedSymbol);
    void select(int? index) => setState(() {
          _selectedSymbol = index == null ? null : rows[index].symbol;
        });
    final chart = switch (true) {
      _ when loading => const Center(child: CircularProgressIndicator()),
      _ when rows.isEmpty => (total != null && total > 0 || historyPending
          ? const SizedBox.expand()
          : const Center(child: Text('No holdings on this date'))),
      _ => MarketDonutChart(
          slices: [
            for (var i = 0; i < rows.length; i++)
              MarketDonutSlice(
                value: rows[i].value,
                color: colors[i],
                label: rows[i].symbol.startsWith('cash:')
                    ? rows[i].name
                    : rows[i].symbol,
              ),
          ],
          selectedIndex: selected < 0 ? null : selected,
          onSelectionChanged: select,
          centerSpaceRadius: 55,
          radius: 60,
          selectedRadius: 75,
        )
    };
    final allocation = rows.fold<double>(0, (sum, row) => sum + row.value);
    Widget holding(BuildContext context, int index) {
      final row = rows[index];
      final pct = allocation > 0 ? row.value / allocation * 100 : 0.0;
      void toggle() => select(selected == index ? null : index);
      final note = row.isCash
          ? '${formatCashAllocationPercent(pct)}% of portfolio'
          : null;
      return KeyedSubtree(
        key: ValueKey('combined-holding-${row.symbol}'),
        child: desktop
            ? _DesktopAllocationRow(
                color: colors[index],
                symbol: row.symbol,
                name: row.name,
                value: row.value,
                allocationPct: pct,
                change: changes[row.symbol],
                selected: selected == index,
                onTap: toggle,
              )
            : _LegendTile(
                color: colors[index],
                symbol: row.symbol,
                name: row.name,
                value: row.value,
                allocationPct: pct,
                changePct: changes[row.symbol]?.percent ?? double.nan,
                changeGain: changes[row.symbol]?.gain ?? double.nan,
                note: note,
                isHighlighted: selected == index,
                onTap: toggle,
              ),
      );
    }

    if (desktop) {
      final colorScheme = theme.colorScheme;
      final stockValue = rows
          .where((row) => !row.isCash)
          .fold<double>(0, (sum, row) => sum + row.value);
      final gainKnown = !historyPending && gain != null && gain.isFinite;
      final holdingsList = Scrollbar(
        controller: _allocationScroll,
        child: ListView.separated(
          controller: _allocationScroll,
          padding: const EdgeInsets.only(right: 12),
          itemCount: rows.length,
          itemBuilder: holding,
          separatorBuilder: (_, __) => const SizedBox(height: 14),
        ),
      );
      Widget desktopChart(bool compact) {
        if (loading || historyPending && rows.isEmpty) {
          return chart;
        }
        if (rows.isEmpty) return chart;
        return Stack(
          alignment: Alignment.center,
          children: [
            MarketDonutChart(
              slices: [
                for (var i = 0; i < rows.length; i++)
                  MarketDonutSlice(
                    value: rows[i].value,
                    color: colors[i],
                    label: rows[i].symbol.startsWith('cash:')
                        ? rows[i].name
                        : rows[i].symbol,
                  ),
              ],
              selectedIndex: selected < 0 ? null : selected,
              onSelectionChanged: select,
              centerSpaceRadius: compact ? 48 : 72,
              radius: compact ? 54 : 75,
              selectedRadius: compact ? 60 : 90,
            ),
            IgnorePointer(
              child: SizedBox(
                width: compact ? 108 : 132,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      selected < 0
                          ? context.l10n.text('Holdings')
                          : rows[selected].symbol,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      selected < 0
                          ? '${rows.length} ${context.l10n.text('positions')}'
                          : fmtCurrency(rows[selected].value),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      }

      final String cashDetail;
      if (loading || historyPending) {
        cashDetail = 'Cash: —';
      } else if (cash == null) {
        cashDetail = cashLabel;
      } else {
        cashDetail = 'Cash · ${fmtCurrency(cash)}';
      }
      final String gainValue;
      if (historyPending) {
        gainValue = '—';
      } else if (gainKnown) {
        gainValue = '${gain >= 0 ? '+' : ''}${fmtCurrency(gain)}';
      } else {
        gainValue = 'Unavailable';
      }
      final String gainDetail;
      if (historyPending) {
        gainDetail = ' ';
      } else if (gainPct.isFinite) {
        gainDetail = '${gainPct >= 0 ? '+' : ''}${gainPct.toStringAsFixed(2)}%';
      } else {
        gainDetail = 'History does not cover this period';
      }
      final Color gainColor;
      final IconData gainIcon;
      if (!gainKnown) {
        gainColor = colorScheme.onSurface;
        gainIcon = Icons.trending_flat_rounded;
      } else if (gain >= 0) {
        gainColor = financialGainColor(context);
        gainIcon = Icons.trending_up_rounded;
      } else {
        gainColor = financialLossColor(context);
        gainIcon = Icons.trending_down_rounded;
      }

      return LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          child: SizedBox(
            height: constraints.maxHeight < 840 ? 840 : constraints.maxHeight,
            child: Padding(
              padding: desktopPagePadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DesktopPageHeader(
                    title: 'Combined · ${context.l10n.text('Portfolio')}',
                    subtitle: subtitle,
                    leading: const ProfilePicker(allowCombined: true),
                    actions: [_refreshButton(), const CurrencyButtons()],
                  ),
                  const SizedBox(height: 20),
                  picker,
                  const SizedBox(height: 12),
                  desktopMetricGrid(
                    minCardWidth: 270,
                    cards: [
                      _DesktopPortfolioMetric(
                        label: label,
                        value: displayTotal,
                        valueKey: const Key('combined-total-value'),
                        icon: Icons.account_balance_wallet_outlined,
                      ),
                      _DesktopPortfolioMetric(
                        label: context.l10n.text('Stock value'),
                        value: loading || historyPending
                            ? '—'
                            : fmtCurrency(stockValue),
                        detail: cashDetail,
                        detailKey: const Key('combined-cash-value'),
                        icon: Icons.show_chart_rounded,
                      ),
                      _DesktopPortfolioMetric(
                        label: context.l10n.text(
                          cutoff == null ? 'Unrealized P/L' : 'Total P/L',
                        ),
                        value: gainValue,
                        detail: gainDetail,
                        valueColor: gainColor,
                        icon: gainIcon,
                      ),
                      _DesktopPortfolioMetric(
                        label: context.l10n.text('Positions'),
                        value: loading || historyPending
                            ? '—'
                            : rows
                                .where((row) => !row.isCash)
                                .length
                                .toString(),
                        detail: cutoff == null
                            ? context.l10n.text('Currently open')
                            : 'Held on this date',
                        icon: Icons.view_list_outlined,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: Card(
                      margin: EdgeInsets.zero,
                      clipBehavior: Clip.antiAlias,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              context.l10n.text('Allocation'),
                              style: theme.textTheme.titleLarge,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              cutoff == null
                                  ? context.l10n.text(
                                      'How your portfolio is distributed',
                                    )
                                  : DateFormat.yMMMd().format(cutoff),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 28),
                            Expanded(
                              child: LayoutBuilder(
                                builder: (context, box) {
                                  final compact = box.maxWidth < 600;
                                  final donut = Center(
                                    child: AspectRatio(
                                      aspectRatio: 1,
                                      child: desktopChart(compact),
                                    ),
                                  );
                                  if (compact) {
                                    return Column(
                                      children: [
                                        SizedBox(height: 220, child: donut),
                                        const SizedBox(height: 14),
                                        Expanded(child: holdingsList),
                                      ],
                                    );
                                  }
                                  return Row(
                                    children: [
                                      Expanded(flex: 5, child: donut),
                                      const SizedBox(width: 28),
                                      Expanded(flex: 6, child: holdingsList),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return SafeArea(
      child: RefreshIndicator(
        onRefresh: _refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: _SummaryCard(
                  displayTotal: displayTotal,
                  totalLabel: label,
                  totalGain: gain ?? double.nan,
                  totalGainPct: gainPct,
                  historyPending: historyPending,
                  valueKey: const Key('combined-total-value'),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(36, 8, 36, 0),
                child: Wrap(
                  spacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(subtitle),
                    Text(cashLabel, key: const Key('combined-cash-value')),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(36, 12, 36, 8),
                child: picker,
              ),
            ),
            SliverPersistentHeader(
              pinned: true,
              delegate: _PieHeaderDelegate(
                height: 260,
                backgroundColor: theme.scaffoldBackgroundColor,
                child: chart,
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.builder(
                itemCount: rows.length,
                itemBuilder: holding,
              ),
            ),
            const SliverToBoxAdapter(
              child: SizedBox(height: bottomNavScrollClearance),
            ),
          ],
        ),
      ),
    );
  }
}
