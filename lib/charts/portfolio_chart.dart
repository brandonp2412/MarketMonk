part of '../charts_page.dart';

const _combinedChartKey = '__combined_portfolio__';

extension _ChartPortfolioView on ChartsPageState {
  void _prepareCombinedFx(AccountManager manager) {
    final code = currency.currencyName ?? 'USD';
    final accounts = manager.visibleAccounts;
    final performanceByAccount = {
      for (final name in accounts)
        name: manager.ibkrPerformanceCacheFor(name, '1Y'),
    };
    final dates = {
      for (final name in accounts)
        for (final point
            in _portfolioSeriesByAccount[name] ?? const <_DateValue>[])
          temporalFxDay(point.date),
      for (final name in accounts)
        for (final date in (_portfolioCashFlowsByAccount[name] ??
                const <DateTime, double>{})
            .keys)
          temporalFxDay(date),
    }.toList()
      ..sort();
    final key =
        '$code:${context.read<SettingsState>().tradesVersion}:${dates.join(',')}:${performanceByAccount.entries.map((entry) => '${entry.key}:${entry.value.hashCode}').join(',')}';
    if (_combinedFxKey == key) return;
    final historicalDates = <String, Set<DateTime>>{};
    for (final performance in performanceByAccount.values.nonNulls) {
      historicalDates
          .putIfAbsent(performance.currency.toUpperCase(), () => {})
          .addAll([
        if (performance.startDate != null) performance.startDate!,
        ...performance.dates,
      ]);
    }
    final displayDates = {
      ...dates,
      for (final days in historicalDates.values)
        for (final date in days) usSessionDisplayDay(date),
    };
    _combinedFxKey = key;
    _combinedFxPending = true;
    _combinedFxRates = readCachedTemporalRates(displayDates, code);
    _historicalChartRates
      ..clear()
      ..addAll({
        for (final entry in historicalDates.entries)
          entry.key: readCachedTemporalRates(entry.value, entry.key),
      });
    runDetachedTask(
      () async {
        try {
          final localFlows = <String, Map<DateTime, double>>{};
          for (final name in accounts) {
            if (manager.ibkrConfigFor(name).enabled) continue;
            localFlows[name] = combinedHoldingFlows(
              await profileDataRepository.readTradesForAccount(name),
            );
          }
          final rates = await loadTemporalRatesForDates(
            {
              ...displayDates,
              for (final flows in localFlows.values) ...flows.keys,
            },
            code,
          );

          final historical = {
            for (final entry in historicalDates.entries)
              entry.key:
                  await loadTemporalRatesForDates(entry.value, entry.key),
          };
          if (!mounted || _combinedFxKey != key) return;
          _updateState(() {
            _combinedFxRates = rates;
            _combinedLocalFlows = localFlows;
            _historicalChartRates.addAll(historical);
            _combinedFxPending = false;
          });
        } catch (error) {
          if (mounted && _combinedFxKey == key) {
            _updateState(() => _combinedFxPending = false);
          }
          rethrow;
        }
      }(),
      'Failed to load Combined exchange rates',
    );
  }

  ({List<CombinedPoint> series, Map<DateTime, double> flows})
      _combinedAccountHistory(AccountManager manager, String name) {
    final performance = manager.ibkrPerformanceCacheFor(name, '1Y');
    if (!_usesIntraday &&
        manager.ibkrConfigFor(name).enabled &&
        !_manualChartCashBalances.containsKey(name)) {
      if (performance == null) return (series: [], flows: {});
      try {
        final converted = historicalAccountSeries(
          performance,
          _historicalChartRates[performance.currency.toUpperCase()] ?? {},
        );
        return (
          series: [
            for (final point in converted.series)
              (date: usSessionDisplayDay(point.date), value: point.value),
          ],
          flows: {
            for (final flow in converted.flows.entries)
              usSessionDisplayDay(flow.key): flow.value,
          },
        );
      } on StateError {
        // Missing broker deposits must not hide valid NAV history.
        // Mark returns unavailable instead of silently treating flows as zero.
        try {
          final values = historicalAccountValues(
            performance,
            _historicalChartRates[performance.currency.toUpperCase()] ?? {},
          );
          return (
            series: [
              for (final point in values)
                (date: usSessionDisplayDay(point.date), value: point.value),
            ],
            flows: {
              for (final date in performance.dates)
                usSessionDisplayDay(date): double.nan,
            },
          );
        } on StateError {
          return (series: [], flows: {});
        }
      }
    }
    return (
      series: [
        for (final point
            in _portfolioSeriesByAccount[name] ?? const <_DateValue>[])
          (date: point.date, value: point.value),
      ],
      flows: (_usesIntraday || _manualChartCashBalances.containsKey(name))
          ? _portfolioCashFlowsByAccount[name] ?? {}
          : _combinedLocalFlows[name] ?? {}
    );
  }

  List<_DateValue> _combinedChartSeries(AccountManager manager) {
    _prepareCombinedFx(manager);
    var points = combinePortfolioSeries([
      for (final name in manager.visibleAccounts)
        _combinedAccountHistory(manager, name).series,
    ]);
    if (!_usesIntraday && points.isNotEmpty) {
      var baseline = 0;
      if (days > 0) {
        baseline = (points.length - days).clamp(0, points.length - 1);
      } else {
        final anchor = points.last.date;
        final cutoff =
            DateTime(anchor.year - years, anchor.month - months, anchor.day);
        for (var index = 0; index < points.length; index++) {
          if (!points[index].date.isAfter(cutoff)) baseline = index;
        }
      }
      points = points.sublist(baseline);
    }
    final spot = allRatesFromUsd[currency.currencyName ?? 'USD'];
    if (spot == null || !spot.isFinite || spot <= 0) return [];
    if (points.any(
      (point) => !_combinedFxRates.containsKey(temporalFxDay(point.date)),
    )) return [];
    return [
      for (final point in points)
        _DateValue(
          point.date,
          point.value * _combinedFxRates[temporalFxDay(point.date)]! / spot,
        ),
    ];
  }

  List<CombinedReturnPoint> _combinedReturnTimeline(
    AccountManager manager,
  ) {
    final accounts = manager.visibleAccounts;
    final performance = _combinedSummaryPerformance(manager);
    if (accounts.isEmpty || performance == null) return [];
    for (final name in accounts) {
      if (!manager.ibkrConfigFor(name).enabled) continue;
      final history = manager.ibkrPerformanceCacheFor(name, '1Y');
      if (history == null) continue;
      final hasCashFlows = history.cashFlows.length == history.dates.length;
      final hasReturns = history.returns.length == history.dates.length &&
          history.returnDates.length == history.dates.length;
      if (!hasCashFlows && !hasReturns) return [];
    }
    final now = DateTime.now();
    return combinePortfolioReturns(
      {
        for (final name in accounts)
          name: [
            for (final point in _visibleValues(
              _portfolioSeriesByAccount[name] ?? const <_DateValue>[],
            ))
              (date: point.date, value: point.value),
          ],
      },
      {
        for (final name in accounts)
          name: _portfolioCashFlowsByAccount[name] ?? const {},
      },
      currentDate: _customChartRange == null
          ? DateTime(now.year, now.month, now.day)
          : null,
      currentValue:
          _customChartRange == null ? _combinedCurrentValueUsd(manager) : null,
      currentPerformance: _customChartRange == null ? performance : null,
    );
  }

  Map<DateTime, double> _combinedChartFlows(AccountManager manager) {
    final spot = allRatesFromUsd[currency.currencyName ?? 'USD'];
    if (spot == null || !spot.isFinite || spot <= 0) return {};
    for (final name in manager.visibleAccounts) {
      final performance = manager.ibkrPerformanceCacheFor(name, '1Y');
      if (performance == null || _manualChartCashBalances.containsKey(name))
        continue;
      try {
        historicalAccountSeries(
          performance,
          _historicalChartRates[performance.currency.toUpperCase()] ?? {},
        );
      } on StateError {
        return {
          for (final date in performance.dates)
            usSessionDisplayDay(date): double.nan,
        };
      }
    }
    return combinePortfolioFlows([
      for (final name in manager.visibleAccounts)
        {
          for (final flow
              in _combinedAccountHistory(manager, name).flows.entries)
            flow.key: flow.value *
                (_combinedFxRates[temporalFxDay(flow.key)] ?? double.nan) /
                spot,
        },
    ]);
  }

  Widget _buildPortfolioChart(
    BuildContext context,
    SettingsState settings,
    List<Color> accountColors,
  ) {
    // The database watch is local and cheap. Preserve its subscription while
    // Charts is hidden so returning from Portfolio never waits for the same
    // favorite candles again.
    final streamKey = '$_selectedFavorites|$years|$months|$days';
    if (_favoriteChartStreamKey != streamKey) {
      _favoriteChartStreamKey = streamKey;
      _favoriteChartStream =
          (!_usesIntraday || days == 5) && _selectedFavorites.isNotEmpty
              ? (marketDataDatabase.candles.select()
                    ..where(
                      (candle) =>
                          candle.symbol.isIn(
                            _selectedFavorites.map(canonicalMarketSymbol),
                          ) &
                          candle.date.isBiggerThanValue(_requiredCandleStart()),
                    )
                    ..orderBy([(candle) => OrderingTerm.asc(candle.date)]))
                  .watch()
              : null;
    }
    return StreamBuilder<List<StoredCandle>>(
      key: const Key('portfolio-price-stream'),
      stream: _favoriteChartStream,
      builder: (context, snapshot) => _buildCombinedPortfolioChart(
        context,
        settings,
        accountColors,
        snapshot.connectionState == ConnectionState.active
            ? snapshot.data ?? const []
            : _restoredFavoriteCandles ?? const [],
        localPricesReady: _selectedFavorites.isEmpty ||
            _usesIntraday && days != 5 ||
            snapshot.connectionState == ConnectionState.active &&
                snapshot.hasData ||
            _restoredFavoriteCandles != null,
      ),
    );
  }

  Widget _buildCombinedPortfolioChart(
    BuildContext context,
    SettingsState settings,
    List<Color> accountColors,
    List<StoredCandle> favoriteCandles, {
    required bool localPricesReady,
  }) {
    if (_periodTransition || !localPricesReady) {
      return SizedBox(
        height: MediaQuery.of(context).size.height * 0.30,
        child: const Center(
          child: MarketChartLoading(key: Key('chart-period-loading')),
        ),
      );
    }
    final chart = _buildReadyPortfolioChart(
      context,
      settings,
      accountColors,
      favoriteCandles,
      localPricesReady: localPricesReady,
    );
    if (!_portfolioLoading &&
        !_networkLoading &&
        (!_usesIntraday ||
            _selectedFavorites.every(
              (symbol) =>
                  _favoriteIntraday.containsKey(symbol) ||
                  _favoriteIntradayErrors.containsKey(symbol),
            ))) {
      if (_chartPeriodCache.length >= 4 &&
          !_chartPeriodCache.containsKey(_chartPeriodCacheKey)) {
        _chartPeriodCache.remove(_chartPeriodCache.keys.first);
      }
      _chartPeriodCache[_chartPeriodCacheKey] = _CachedChartPeriod(
        series: Map.of(_portfolioSeriesByAccount),
        returns: Map.of(_portfolioReturnSeriesByAccount),
        flows: Map.of(_portfolioCashFlowsByAccount),
        cashBalances: Map.of(_manualChartCashBalances),
        favorites: Map.of(_favoriteIntraday),
        favoriteErrors: Map.of(_favoriteIntradayErrors),
        dailyPreviews: Set.of(_portfolioDailyPreviewAccounts),
        provisionalStarts: Map.of(_provisionalStartByAccount),
        candles: favoriteCandles,
        error: _portfolioError,
      );
    }
    return chart;
  }

  Widget _buildReadyPortfolioChart(
    BuildContext context,
    SettingsState settings,
    List<Color> accountColors,
    List<StoredCandle> favoriteCandles, {
    required bool localPricesReady,
  }) {
    final height = MediaQuery.of(context).size.height * 0.30;

    final hasFavoritePrices = _selectedFavorites.any(
      (symbol) =>
          _favoriteIntraday[symbol]?.candles.isNotEmpty == true ||
          favoriteCandles.any(
            (candle) => candle.symbol == canonicalMarketSymbol(symbol),
          ),
    );
    if (_valuationBook == null &&
        !hasFavoritePrices &&
        _portfolioLoading &&
        _portfolioSeriesByAccount.values.every((series) => series.isEmpty)) {
      return SizedBox(
        height: height,
        child: _pendingRemoteLoads > 0 && localPricesReady
            ? const Center(child: MarketChartLoading())
            : null,
      );
    }
    if (_valuationBook == null &&
        _portfolioError != null &&
        _portfolioSeriesByAccount.values.every((series) => series.isEmpty) &&
        _selectedFavorites.isEmpty) {
      return SizedBox(
        height: height,
        child: Center(child: Text(_portfolioError!)),
      );
    }

    final accountManager = context.read<AccountManager>();
    final accounts = accountManager.accounts;
    final book = _valuationBook;
    final incomplete =
        book == null && InvestmentAccounting.combinedAccountingIncomplete;
    final valueAccount = book == null ? _accountingValueAccount : null;
    final valuesOnly =
        valueAccount != null || (_showCombined && (incomplete || book != null));
    final favoriteOhlcBySymbol = <String,
        Map<DateTime,
            ({double open, double high, double low, double close})>>{};
    final visibleSeries = <String, List<_DateValue>>{};

    for (final symbol in _favoriteStocks.where(
      (symbol) => !valuesOnly && _selectedFavorites.contains(symbol),
    )) {
      if (_usesIntraday) {
        final series = _favoriteIntraday[symbol];
        if (series != null) {
          final divisor = symbolCentDivisor(symbol);
          favoriteOhlcBySymbol[symbol] = {
            for (final bar in series.candles)
              bar.date.toLocal(): (
                open: bar.open / divisor,
                high: bar.high / divisor,
                low: bar.low / divisor,
                close: bar.close / divisor,
              ),
          };
          visibleSeries[symbol] = [
            for (final bar in series.candles)
              _DateValue(
                bar.date.toLocal(),
                bar.close / symbolCentDivisor(symbol),
              ),
          ];
          continue;
        }
        if (days != 5 || !_favoriteIntradayErrors.containsKey(symbol)) continue;
      }
      var candles = favoriteCandles
          .where((candle) => candle.symbol == canonicalMarketSymbol(symbol))
          .toList();
      if (days > 0 && candles.length > days) {
        candles = candles.sublist(candles.length - days);
      }
      if (years > 0 || months > 5) {
        final weekly = <String, StoredCandle>{};
        for (final candle in candles) {
          final day =
              DateTime(candle.date.year, candle.date.month, candle.date.day);
          final weekStart = day.subtract(Duration(days: day.weekday - 1));
          final key = '${weekStart.year}-${weekStart.month}-${weekStart.day}';
          final first = weekly[key];
          if (first == null) {
            weekly[key] = candle;
          } else {
            weekly[key] = candle.copyWith(
              open: first.open,
              high: max(first.high, candle.high),
              low: min(first.low, candle.low),
            );
          }
        }
        candles = weekly.values.toList()
          ..sort((a, b) => a.date.compareTo(b.date));
      }
      if (candles.isNotEmpty) {
        favoriteOhlcBySymbol[symbol] = {
          for (final candle in candles)
            candle.date: (
              open: candle.open / candleCentDivisor(candle),
              high: candle.high / candleCentDivisor(candle),
              low: candle.low / candleCentDivisor(candle),
              close: candle.close / candleCentDivisor(candle),
            ),
        };
        visibleSeries[symbol] = [
          for (final candle in candles)
            _DateValue(candle.date, candle.close / candleCentDivisor(candle)),
        ];
      }
    }

    final bookPoints = <String, List<HistoricalValuation>>{};
    for (final account in accounts) {
      final lifecycle = _historicalAccount(accountManager, account);
      final closed = lifecycle?.closed == true;
      if (closed && (book == null || !_closedChartOverlaps(lifecycle!)))
        continue;
      final recorded = switch (true) {
        _ when book != null && !_usesIntraday => (closed
            ? lifecycle!.lifetimePoints
            : _valuationAccountPoints(accountManager, account)),
        _ => const <HistoricalValuation>[]
      };
      if (recorded.isNotEmpty) bookPoints[account] = recorded;
      final series = recorded.isNotEmpty
          ? _valuationChartPoints(recorded)
          : _portfolioSeriesByAccount[account];
      final manual = !accountManager.ibkrConfigFor(account).enabled;
      if (!_showCombined &&
          !accountManager.isAccountHidden(account) &&
          (valueAccount != null
              ? valueAccount == account
              : !_hiddenAccounts.contains(account) &&
                  !(incomplete && manual)) &&
          series != null &&
          series.isNotEmpty) {
        visibleSeries[account] = series;
      }
    }

    final recordedCombined = _showCombined && book != null && !_usesIntraday
        ? _valuationCombinedPoints(accountManager)
        : const <HistoricalValuation>[];
    final combinedReturns = _showCombined && recordedCombined.isEmpty
        ? _combinedReturnTimeline(accountManager)
        : const <CombinedReturnPoint>[];
    final combinedReturnPercents = {
      for (final point in combinedReturns) point.date: point.percent,
    };
    final combinedIsReturn = combinedReturns.length > 1;
    if (_showCombined) {
      if (recordedCombined.isNotEmpty) {
        visibleSeries[_combinedChartKey] =
            _valuationChartPoints(recordedCombined);
        bookPoints[_combinedChartKey] = recordedCombined;
      } else if (combinedIsReturn) {
        visibleSeries[_combinedChartKey] = [
          for (final point in cashFlowAdjustedCombinedValues(combinedReturns))
            _DateValue(point.date, point.value),
        ];
      } else {
        final combined = _combinedChartSeries(accountManager);
        if (combined.isNotEmpty) visibleSeries[_combinedChartKey] = combined;
      }
    }

    if (visibleSeries.isEmpty) {
      if (_showCombined &&
          (_combinedFxPending ||
              _portfolioLoading ||
              _pendingRemoteLoads > 0)) {
        return SizedBox(
          height: height,
          child: const Center(child: MarketChartLoading()),
        );
      }
      if (_pendingRemoteLoads > 0 && localPricesReady) {
        return SizedBox(
          height: height,
          child: const Center(child: MarketChartLoading()),
        );
      }
      final allEmpty = _portfolioSeriesByAccount.values.every(
        (series) => series.isEmpty,
      );
      final hasCachedHoldings = accounts.any(
        (name) =>
            accountManager.portfolioCacheFor(name)?.positions.isNotEmpty ??
            false,
      );
      final pricesUnavailable = allEmpty && hasCachedHoldings;
      final combinedUnavailable =
          _showCombined && accountManager.visibleAccounts.isNotEmpty;
      return SizedBox(
        height: height,
        child: AppEmptyState(
          compact: true,
          icon: combinedUnavailable || allEmpty
              ? Icons.candlestick_chart_rounded
              : Icons.visibility_off_rounded,
          title: switch (true) {
            _ when combinedUnavailable => 'Combined history unavailable',
            _ when valueAccount != null => 'No holdings in this period',
            _ when pricesUnavailable =>
              context.l10n.text('Historical prices unavailable'),
            _ when allEmpty => context.l10n.text('No trades yet'),
            _ => context.l10n.text('All portfolios are hidden'),
          },
          message: switch (true) {
            _ when combinedUnavailable =>
              'One or more portfolios lack overlapping historical values or exchange rates.',
            _ when valueAccount != null =>
              'Select a longer period to view historical holdings.',
            _ when pricesUnavailable =>
              context.l10n.text('No market data found'),
            _ when allEmpty => context.l10n.text(
                'Search for a stock to start building your portfolio history.',
              ),
            _ => context.l10n.text(
                'Show your portfolios again to restore the chart.',
              ),
          },
          actionLabel: switch (true) {
            _ when combinedUnavailable => context.l10n.text('Refresh'),
            _ when pricesUnavailable => context.l10n.text('Refresh'),
            _ when allEmpty => context.l10n.text('Search stocks'),
            _ => context.l10n.text('Show all'),
          },
          actionIcon: switch (true) {
            _ when combinedUnavailable => Icons.refresh_rounded,
            _ when pricesUnavailable => Icons.refresh_rounded,
            _ when allEmpty => Icons.search_rounded,
            _ => Icons.visibility_rounded,
          },
          secondaryActionLabel: context.l10n.text('Import'),
          secondaryActionIcon: Icons.file_upload_outlined,
          onSecondaryAction:
              allEmpty && !combinedUnavailable && !pricesUnavailable
                  ? () => SettingsDataTransfer.showImportPicker(context)
                  : null,
          onAction: () {
            if (combinedUnavailable) {
              _combinedFxKey = null;
              runDetachedTask(
                _refreshCurrentChart(),
                'Failed to refresh Combined chart',
              );
            } else if (pricesUnavailable) {
              runDetachedTask(
                _refreshCurrentChart(),
                'Failed to refresh chart',
              );
            } else if (allEmpty) {
              _updateState(() => _mode = _ChartMode.searching);
              _searchFocus.requestFocus();
            } else {
              _updateState(_hiddenAccounts.clear);
            }
          },
        ),
      );
    }

    final allDates = <DateTime>{};
    for (final series in visibleSeries.values) {
      for (final point in series) {
        allDates.add(point.date);
      }
    }
    final sortedDates = allDates.toList()..sort();
    final chartStart = _usesIntraday ? null : _requiredCandleStart();
    final chartPositions = chartStart == null
        ? null
        : [
            for (final date in sortedDates)
              date.difference(chartStart).inMinutes / Duration.minutesPerDay,
          ];
    final dateIndex = <DateTime, int>{
      for (var index = 0; index < sortedDates.length; index++)
        sortedDates[index]: index,
    };

    final singleLine = visibleSeries.length == 1;
    final scaleForComparison = !valuesOnly &&
        (!singleLine ||
            _selectedFavorites.isNotEmpty ||
            visibleSeries.keys.any(
              (name) =>
                  _historicalAccount(accountManager, name)?.closed == true,
            ));
    final chartSeries = <MarketLineChartSeries>[];
    final chartCandles = <MarketCandlePoint>[];
    final candleTooltipRowsByIndex = <int, List<String>>{};
    for (final entry in visibleSeries.entries) {
      final accountIndex = accounts.indexOf(entry.key);
      final color = switch (true) {
        _ when entry.key == _combinedChartKey =>
          Theme.of(context).colorScheme.primary,
        _ => _selectedFavorites.contains(entry.key)
            ? _favoriteColor(entry.key)
            : accountColors[accountIndex.clamp(0, accountColors.length - 1)]
      };
      final cashFlows = switch (true) {
        _ when valuesOnly => <DateTime, double>{},
        _ => entry.key == _combinedChartKey
            ? _combinedChartFlows(accountManager)
            : _portfolioCashFlowsByAccount[entry.key] ?? const {}
      };
      final isCombinedReturn =
          entry.key == _combinedChartKey && combinedIsReturn;
      final isPortfolio =
          entry.key == _combinedChartKey || accounts.contains(entry.key);
      final visiblePoints = _visibleValues(entry.value);
      final firstPoint =
          visiblePoints.isEmpty ? entry.value.first : visiblePoints.first;
      final brokerFactors = incomplete && isPortfolio && !isCombinedReturn
          ? {
              for (final point in _portfolioReturnSeriesByAccount[entry.key] ??
                  <_DateValue>[])
                point.date: point.value,
            }
          : <DateTime, double>{};
      final recorded = bookPoints[entry.key];
      final recordedReturns = switch (true) {
        _ when recorded == null => <DateTime, double>{},
        _ => {
            for (final p in _valuationTimeline(
              recorded,
              lifetime:
                  _historicalAccount(accountManager, entry.key)?.closed == true,
              grossCapital: !accountManager.ibkrConfigFor(entry.key).enabled,
            ))
              p.date: p.basis > 0 ? p.gain / p.basis * 100 : 0.0,
          }
      };
      final comparisonValues = [
        for (final point in entry.value)
          if (recordedReturns.containsKey(point.date))
            1 + recordedReturns[point.date]! / 100
          else if (brokerFactors.isNotEmpty)
            brokerFactors[point.date] ?? 1.0
          else if (isCombinedReturn)
            1 + (combinedReturnPercents[point.date] ?? 0) / 100
          else if (isPortfolio)
            !point.date.isAfter(firstPoint.date)
                ? 1.0
                : 1 +
                    (portfolioPeriodPerformance(
                              startingValue: firstPoint.value,
                              endingValue: point.value,
                              startDate: firstPoint.date,
                              endDate: point.date,
                              cashFlows: cashFlows,
                            )?.percent ??
                            0) /
                        100
          else
            point.value,
      ];
      final displayValues = switch (true) {
        _ when scaleForComparison => recordedReturns.isNotEmpty
            ? [
                for (final point in entry.value)
                  recordedReturns[point.date] ?? 0.0,
              ]
            : scalePortfolioSeriesForComparison(comparisonValues),
        _ => entry.value.map((point) => point.value).toList(growable: false)
      };
      final baseline = comparisonValues.firstWhere(
        (value) => value.isFinite && value.abs() > 1e-9,
        orElse: () => 0,
      );
      double chartValue(double value) {
        if (!scaleForComparison) return value;
        if (baseline == 0) return 0;
        return (value / baseline - 1) * 100;
      }

      final seriesIndex = chartSeries.length;
      final ohlcByDate = favoriteOhlcBySymbol[entry.key];
      for (var index = 0; index < entry.value.length; index++) {
        final point = entry.value[index];
        final column = dateIndex[point.date]!;
        final rawOhlc = ohlcByDate?[point.date];
        if (rawOhlc != null) {
          chartCandles.add(
            MarketCandlePoint(
              column: column,
              seriesIndex: seriesIndex,
              open: chartValue(rawOhlc.open),
              high: chartValue(rawOhlc.high),
              low: chartValue(rawOhlc.low),
              close: chartValue(rawOhlc.close),
            ),
          );
          if (_showCandlesticks) {
            candleTooltipRowsByIndex.putIfAbsent(column, () => []).addAll([
              entry.key,
              'O ${fmtNativeCurrency(rawOhlc.open, symbolCurrency(entry.key))}  H ${fmtNativeCurrency(rawOhlc.high, symbolCurrency(entry.key))}',
              'L ${fmtNativeCurrency(rawOhlc.low, symbolCurrency(entry.key))}  C ${fmtNativeCurrency(rawOhlc.close, symbolCurrency(entry.key))}',
            ]);
          }
        } else {
          final previous =
              index == 0 ? point.value : entry.value[index - 1].value;
          final open =
              index == 0 ? displayValues[index] : displayValues[index - 1];
          final close = displayValues[index];
          chartCandles.add(
            MarketCandlePoint(
              column: column,
              seriesIndex: seriesIndex,
              sampled: true,
              open: open,
              high: max(open, close),
              low: min(open, close),
              close: close,
            ),
          );
          if (_showCandlesticks) {
            candleTooltipRowsByIndex.putIfAbsent(column, () => []).addAll([
              '${entry.key} · sampled',
              isCombinedReturn && scaleForComparison
                  ? 'O ${open.toStringAsFixed(2)}%  C ${close.toStringAsFixed(2)}%'
                  : 'O ${fmtCurrency(previous)}  C ${fmtCurrency(point.value)}',
            ]);
          }
        }
      }
      chartSeries.add(
        MarketLineChartSeries(
          name: entry.key == _combinedChartKey ? 'Combined' : entry.key,
          color: color,
          strokeWidth: 2.5,
          fill: true,
          points: [
            for (var index = 0; index < entry.value.length; index++)
              MarketLineChartPoint(
                chartPositions?[dateIndex[entry.value[index].date]!] ??
                    dateIndex[entry.value[index].date]!.toDouble(),
                displayValues[index],
                comparisonValue:
                    scaleForComparison ? comparisonValues[index] : null,
                column: dateIndex[entry.value[index].date]!,
              ),
          ],
        ),
      );
    }

    final dailyOnly = _usesIntraday &&
        days == 5 &&
        visibleSeries.keys.every(
          (name) => accounts.contains(name)
              ? _portfolioDailyPreviewAccounts.contains(name)
              : !_favoriteIntraday.containsKey(name),
        );
    final formatter = DateFormat(
      _usesIntraday && !dailyOnly
          ? '${settings.dateFormat} HH:mm'
          : settings.dateFormat,
    );
    final axisFormatter = DateFormat(
      _usesIntraday && !dailyOnly ? 'HH:mm' : settings.dateFormat,
    );
    final visibleKeys = visibleSeries.keys.toList();

    return SizedBox(
      height: height,
      child: Column(
        children: [
          if (valuesOnly && book == null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                valueAccount == null ? 'Holdings value' : 'Holdings value',
                style: Theme.of(context).textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ),
          Expanded(
            child: MarketLineChart(
              key: ValueKey('portfolio|$years|$months|$days'),
              range: _chartRangeFor(sortedDates),
              onRangeChanged: (range) => _setChartRange(sortedDates, range),
              pickRange: _pickingChartRange,
              series: chartSeries,
              candles: chartCandles,
              showCandlesticks: _showCandlesticks,
              candleSelection: _candleSelection,
              candleTooltipTitle: (index) =>
                  index >= 0 && index < sortedDates.length
                      ? formatter.format(sortedDates[index])
                      : '',
              candleTooltipRows: _showCandlesticks
                  ? (index) => candleTooltipRowsByIndex[index] ?? const []
                  : null,
              showRollingAverage: _showRollingAverage,
              xLabels: [
                for (final date in sortedDates) axisFormatter.format(date),
              ],
              pointCount: sortedDates.length,
              xAxisPositions: chartPositions,
              yLabelFormatter: (value) => scaleForComparison
                  ? fmtChartAxisPercent(value)
                  : fmtCompactCurrency(value),
              tooltipRowLabel: (PlotMark mark) {
                final accountName = mark.seriesIndex < visibleKeys.length
                    ? visibleKeys[mark.seriesIndex]
                    : '';
                final date = mark.index >= 0 && mark.index < sortedDates.length
                    ? sortedDates[mark.index]
                    : null;
                double? actualValue;
                if (date != null) {
                  for (final point
                      in visibleSeries[accountName] ?? const <_DateValue>[]) {
                    if (point.date == date) {
                      actualValue = point.value;
                      break;
                    }
                  }
                }
                final chartAmount = actualValue ?? mark.value;
                final valueLabel = _selectedFavorites.contains(accountName)
                    ? fmtNativeCurrency(
                        chartAmount,
                        symbolCurrency(accountName),
                      )
                    : fmtCurrency(chartAmount);
                final dateLabel = date == null ? '' : formatter.format(date);
                final returnLabel = switch (true) {
                  _ when scaleForComparison =>
                    '${mark.value >= 0 ? '+' : ''}${mark.value.toStringAsFixed(2)}% · ',
                  _ => ''
                };
                return dateLabel.isEmpty
                    ? '$returnLabel$valueLabel'
                    : '$returnLabel$valueLabel · $dateLabel';
              },
              curveLines: settings.curveLines,
              curveSmoothness: settings.curveSmoothness,
              showGridlines: settings.showChartGridlines,
              fillChartArea: settings.fillChartArea,
              leftInset: scaleForComparison ? 72 : 64,
              accessibilityLabel: context.l10n.text('Portfolio performance'),
              accessibilityValue:
                  '${chartSeries.length} ${context.l10n.text('portfolios')}',
            ),
          ),
        ],
      ),
    );
  }

  double? _accountSummaryValueUsd(
    AccountManager manager,
    String name,
    List<_DateValue> series,
  ) {
    final cachedPortfolio = manager.portfolioCacheFor(name);
    var currentValueUsd = cachedPortfolio?.netLiquidationUsd;
    final netLiquidation = cachedPortfolio?.netLiquidation;
    if ((currentValueUsd == null || !currentValueUsd.isFinite) &&
        netLiquidation != null) {
      final rate = allRatesFromUsd[netLiquidation.currency];
      if (rate != null && rate.isFinite && rate > 0) {
        currentValueUsd = netLiquidation.value / rate;
      }
    }
    final estimated = series.isNotEmpty &&
        _provisionalStartByAccount[name] != null &&
        !series.last.date.isBefore(_provisionalStartByAccount[name]!);
    return switch (true) {
      _ when estimated => series.last.value,
      _
          when _manualChartCashBalances.containsKey(name) &&
              _manualChartCashBalances[name] == null =>
        null,
      _ when currentValueUsd != null && currentValueUsd.isFinite =>
        currentValueUsd + (_manualChartCashBalances[name] ?? 0),
      _
          when !manager.ibkrConfigFor(name).enabled &&
              _localValuesUsd.containsKey(name) =>
        _localValuesUsd[name]! + (_manualChartCashBalances[name] ?? 0),
      _ when series.isNotEmpty => series.last.value,
      _ => null,
    };
  }

  PortfolioPeriodPerformance? _accountSummaryPerformance(
    String name,
    List<_DateValue> series,
  ) {
    final visibleSeries = _visibleValues(series);
    return visibleSeries.length > 1
        ? portfolioPeriodPerformance(
            startingValue: visibleSeries.first.value,
            endingValue: visibleSeries.last.value,
            startDate: visibleSeries.first.date,
            endDate: visibleSeries.last.date,
            cashFlows: _portfolioCashFlowsByAccount[name] ?? const {},
          )
        : null;
  }

  double? _combinedCurrentValueUsd(AccountManager manager) {
    final recorded = _valuationCombinedPoints(manager);
    if (recorded.isNotEmpty)
      return recorded.last.value(_valuationCurrency) / _valuationSpot;
    final accounts = manager.visibleAccounts;
    if (accounts.isEmpty) return null;
    var total = 0.0;
    for (final name in accounts) {
      final value = _accountSummaryValueUsd(
        manager,
        name,
        _portfolioSeriesByAccount[name] ?? const <_DateValue>[],
      );
      if (value == null || !value.isFinite) return null;
      total += value;
    }
    return total;
  }

  PortfolioPeriodPerformance? _combinedSummaryPerformance(
    AccountManager manager,
  ) {
    final recorded = _valuationCombinedPoints(manager);
    if (recorded.isNotEmpty) return _valuationPerformance(recorded);
    if (InvestmentAccounting.combinedAccountingIncomplete) return null;
    final accounts = manager.visibleAccounts;
    if (accounts.isEmpty) return null;
    var gain = 0.0;
    var basis = 0.0;
    for (final name in accounts) {
      final performance = _accountSummaryPerformance(
        name,
        _portfolioSeriesByAccount[name] ?? const <_DateValue>[],
      );
      if (performance == null) return null;
      gain += performance.gain;
      basis += performance.basis;
    }
    if (!gain.isFinite || !basis.isFinite || basis <= 0) return null;
    return PortfolioPeriodPerformance(gain, basis);
  }

  Widget _buildCombinedSelector() => Builder(
        builder: (context) {
          final manager = context.read<AccountManager>();
          final currentValue = _combinedCurrentValueUsd(manager);
          final performance = _combinedSummaryPerformance(manager);
          final theme = Theme.of(context);
          final hasHistory = performance != null;
          final percent = performance?.percent ?? 0.0;
          final gain = performance?.gain ?? 0.0;
          final neutralColor = theme.colorScheme.onSurfaceVariant;
          final returnColor = switch (true) {
            _ when !hasHistory || !percent.isFinite || percent.abs() < 0.005 =>
              neutralColor,
            _ => percent > 0
                ? financialGainColor(context)
                : financialLossColor(context)
          };
          final changeColor = switch (true) {
            _ when !hasHistory || !gain.isFinite || gain.abs() < 0.005 =>
              neutralColor,
            _ => gain > 0
                ? financialGainColor(context)
                : financialLossColor(context)
          };
          final totalValue = currentValue;

          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ListTile(
              dense: true,
              key: const Key('chart-account-selector-combined'),
              selected: _showCombined,
              selectedColor: theme.colorScheme.primary,
              onTap: () => _updateState(() {
                _accountingValueAccount = null;
                _showCombined = !_showCombined;
              }),
              leading: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: _showCombined
                      ? theme.colorScheme.primary
                      : theme.colorScheme.surfaceContainerHighest,
                  shape: BoxShape.circle,
                ),
              ),
              title: const Text('Combined'),
              subtitle: Text(
                switch (true) {
                  _ when hasHistory =>
                    '${percent > 0 ? '+' : ''}${percent.abs() < 0.005 ? '0.00' : percent.toStringAsFixed(2)}%',
                  _ => '—'
                },
                maxLines: 1,
                style:
                    theme.textTheme.titleMedium!.copyWith(color: returnColor),
              ),
              trailing: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 110),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      totalValue == null ? '—' : fmtCurrency(totalValue),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: theme.textTheme.titleMedium!.copyWith(height: 1.1),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      switch (true) {
                        _ when hasHistory =>
                          '${gain >= 0 ? '+' : ''}${fmtCurrency(gain)}',
                        _ => '—'
                      },
                      maxLines: 1,
                      style: TextStyle(
                        color: changeColor,
                        fontSize: 13,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );

  Widget _buildPortfolioSummary(
    BuildContext context,
    List<Color> accountColors,
  ) {
    final manager = context.read<AccountManager>();
    final accounts = manager.accounts;
    if (accounts.isEmpty) return const SizedBox.shrink();
    final visible = accounts.where((name) => !manager.isAccountHidden(name));
    final closed = visible
        .where((name) => _historicalAccount(manager, name)?.closed == true)
        .toList();
    Widget rowFor(String name) => _buildAccountSummaryRow(
          context,
          accounts,
          name,
          _portfolioSeriesByAccount[name] ?? const [],
          accountColors,
        );

    final rows = Column(
      children: [
        _buildCombinedSelector(),
        for (final name in visible)
          if (!closed.contains(name)) rowFor(name),
        if (closed.isNotEmpty)
          ExpansionTile(
            key: const PageStorageKey('closed-portfolio-summary'),
            title: const Text('Closed portfolios'),
            subtitle: Text('${closed.length} portfolios'),
            initiallyExpanded: false,
            shape: const Border(),
            collapsedShape: const Border(),
            tilePadding: const EdgeInsets.symmetric(horizontal: 16),
            childrenPadding: EdgeInsets.zero,
            children: [for (final name in closed) rowFor(name)],
          ),
      ],
    );
    return Padding(
      key: const Key('portfolio-summary-content'),
      padding: EdgeInsets.symmetric(
        horizontal: isDesktopLayout(context) ? desktopPagePadding.left : 16,
        vertical: 8,
      ),
      child: isDesktopLayout(context)
          ? Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: rows,
              ),
            )
          : rows,
    );
  }

  Widget _buildAccountSummaryRow(
    BuildContext context,
    List<String> accounts,
    String accountName,
    List<_DateValue> series,
    List<Color> accountColors,
  ) {
    final idx = accounts.indexOf(accountName);
    final dotColor = accountColors[idx.clamp(0, accountColors.length - 1)];
    final accountManager = context.read<AccountManager>();
    final lifecycle = _historicalAccount(accountManager, accountName);
    final closed = lifecycle?.closed == true;
    final exit = lifecycle?.effectiveExitDate;
    final outsidePeriod = closed && !_closedChartOverlaps(lifecycle!);
    final recorded = closed && _valuationBook != null
        ? lifecycle!.lifetimePoints
        : _valuationAccountPoints(accountManager, accountName);
    final holdingsOnly = recorded.isEmpty &&
        InvestmentAccounting.combinedAccountingIncomplete &&
        !accountManager.ibkrConfigFor(accountName).enabled;
    final performance = switch (true) {
      _ when recorded.isNotEmpty => (closed
          ? historicalPerformance(
              recorded,
              _valuationCurrency,
              _valuationSpot,
            )
          : _valuationPerformance(
              recorded,
              grossCapital: !accountManager.ibkrConfigFor(accountName).enabled,
            )),
      _ => holdingsOnly ? null : _accountSummaryPerformance(accountName, series)
    };
    final hasHistory = performance != null;
    final pct = performance?.percent ?? 0.0;
    final change = performance?.gain ?? 0.0;
    final displayPct = pct.abs() < 0.005 ? 0.0 : pct;
    final neutralColor = Theme.of(context).colorScheme.onSurfaceVariant;
    final returnColor = switch (true) {
      _ when !hasHistory || !pct.isFinite || displayPct == 0 => neutralColor,
      _ => displayPct > 0
          ? financialGainColor(context)
          : financialLossColor(context)
    };
    final changeColor = switch (true) {
      _ when !hasHistory || !change.isFinite || change.abs() < 0.005 =>
        neutralColor,
      _ =>
        change > 0 ? financialGainColor(context) : financialLossColor(context)
    };
    final isHidden = outsidePeriod ||
        (holdingsOnly
            ? _accountingValueAccount != accountName
            : _hiddenAccounts.contains(accountName) ||
                _accountingValueAccount != null);
    final summaryValue = switch (true) {
      _ when recorded.isNotEmpty => (closed
              ? historicalCashOut(recorded, _valuationCurrency)
              : recorded.last.value(_valuationCurrency)) /
          _valuationSpot,
      _ => _accountSummaryValueUsd(accountManager, accountName, series)
    };
    final theme = Theme.of(context);
    final historical =
        recorded.isEmpty ? _historicalAccountSummaries[accountName] : null;
    final sourceAmount = switch (true) {
      _ when historical?.currency == null => null,
      _ => switch (true) {
          _ when maskCurrencyAmounts => '••••',
          _ => NumberFormat.currency(
              name: historical!.currency,
              symbol: switch (true) {
                _ when historical.currency == 'USD' => 'US\$',
                _ => historical.currency == 'NZD'
                    ? 'NZ\$'
                    : '${historical.currency} '
              },
              decimalDigits: 2,
            ).format(historical.amount)
        }
    };

    Widget returnLabel() => Text(
          (switch (true) {
            _ when historical != null => 'No open positions',
            _ when holdingsOnly => 'Holdings value',
            _ when hasHistory => <String>[
                if (displayPct > 0) '+',
                displayPct.toStringAsFixed(2),
                '%',
              ].join(),
            _ when _portfolioLoading => '—',
            _ => '—',
          }),
          maxLines: 1,
          style: (holdingsOnly
                  ? theme.textTheme.bodySmall!
                  : theme.textTheme.titleMedium!)
              .copyWith(color: returnColor),
        );

    final valueText = Text(
      switch (true) {
        _ when closed && hasHistory =>
          (change >= 0 ? '+' : '') + fmtCurrency(change),
        _ => switch (true) {
            _ when historical != null => (sourceAmount ?? 'Closed'),
            _ => summaryValue == null ? '—' : fmtCurrency(summaryValue)
          }
      },
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.right,
      style: theme.textTheme.titleMedium!.copyWith(height: 1.1),
    );
    final changeText = Text(
      switch (true) {
        _ when closed && hasHistory => 'Realised P/L',
        _ when historical != null && sourceAmount != null =>
          historical.realized ? 'Realised stock P/L' : 'Sale proceeds',
        _ when historical != null => 'Historical account',
        _ when hasHistory => (change >= 0 ? '+' : '') + fmtCurrency(change),
        _ when _portfolioLoading => '—',
        _ => '—',
      },
      maxLines: 1,
      style: TextStyle(color: changeColor, fontSize: 13, height: 1.1),
    );
    return Column(
      children: [
        Semantics(
          enabled: !_showCombined,
          child: IgnorePointer(
            ignoring: _showCombined || outsidePeriod,
            child: AnimatedOpacity(
              opacity:
                  _showCombined || (isHidden && !holdingsOnly && !outsidePeriod)
                      ? 0.35
                      : 1.0,
              duration: const Duration(milliseconds: 200),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: DesktopContextMenu(
                  actions: [
                    DesktopMenuAction(
                      context.l10n.text('Show only this account'),
                      () => _updateState(() {
                        _showCombined = false;
                        _accountingValueAccount =
                            holdingsOnly ? accountName : null;
                        _hiddenAccounts.clear();
                        _hiddenAccounts.addAll(
                          accounts.where((name) => name != accountName),
                        );
                      }),
                      icon: Icons.visibility_rounded,
                    ),
                    if (_hiddenAccounts.isNotEmpty)
                      DesktopMenuAction(
                        context.l10n.text('Show all accounts'),
                        () => _updateState(_hiddenAccounts.clear),
                        icon: Icons.visibility_rounded,
                      ),
                  ],
                  copyText:
                      '$accountName: ${valueText.data} · ${changeText.data}',
                  copyLabel: context.l10n.text('Copy account summary'),
                  child: ListTile(
                    dense: true,
                    key: Key('chart-account-selector-$accountName'),
                    selected: _isViFocusedAccount(accountName),
                    selectedColor: theme.colorScheme.primary,
                    onLongPress: () => showModalBottomSheet<void>(
                      context: context,
                      showDragHandle: true,
                      builder: (sheetContext) => SafeArea(
                        child: ListTile(
                          leading: const Icon(Icons.visibility_off_outlined),
                          title: Text(context.l10n.text('Hide this account')),
                          onTap: () {
                            Navigator.pop(sheetContext);
                            unawaited(
                              accountManager.setAccountHidden(
                                accountName,
                                true,
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    onTap: () => _updateState(() {
                      _showCombined = false;
                      if (holdingsOnly) {
                        _accountingValueAccount =
                            _accountingValueAccount == accountName
                                ? null
                                : accountName;
                        return;
                      }
                      if (_accountingValueAccount != null) {
                        _accountingValueAccount = null;
                        _hiddenAccounts.remove(accountName);
                        return;
                      }
                      if (isHidden) {
                        _hiddenAccounts.remove(accountName);
                      } else {
                        _hiddenAccounts.add(accountName);
                      }
                    }),
                    leading: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: isHidden
                            ? theme.colorScheme.surfaceContainerHighest
                            : dotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    title: Text(
                      accountName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: closed && exit != null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              returnLabel(),
                              Text(
                                'Exited ${DateFormat(context.read<SettingsState>().dateFormat).format(exit)}',
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          )
                        : returnLabel(),
                    isThreeLine: closed && exit != null,
                    trailing: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: historical != null ? 145 : 110,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          valueText,
                          const SizedBox(height: 2),
                          changeText,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
