import 'dart:async';

import 'package:drift/drift.dart';
import 'package:material_ui/material_ui.dart' as material;
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import 'package:market_monk/adaptive_layout.dart';
import 'package:market_monk/accounts/account_manager.dart';
import 'package:market_monk/candle_ticker.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/empty_state.dart';
import 'package:market_monk/l10n/app_localizations.dart';
import 'package:market_monk/logging.dart';
import 'package:market_monk/market_data_store.dart';
import 'package:market_monk/market_line_chart.dart';
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/ticker_line.dart';
import 'package:market_monk/utils.dart';
import 'package:provider/provider.dart';

class EditTickerPage extends StatefulWidget {
  final String? symbol;

  const EditTickerPage({super.key, this.symbol});

  @override
  State<EditTickerPage> createState() => _EditTickerPageState();
}

class _EditTickerPageState extends State<EditTickerPage> {
  late var symbol = TextEditingController(text: widget.symbol);
  final amount = TextEditingController(text: '1');
  final purchasedAt = TextEditingController();
  DateTime _purchasedDate = DateTime.now();
  final price = TextEditingController(text: '0');
  final quoteUnit = TextEditingController();

  Stream<List<CandleTicker>>? stream;
  bool autoSetCreated = false;
  bool autoSetPrice = false;
  bool loading = false;
  bool _isSell = false;
  String _nativeCurrency = 'USD';
  int years = 0;
  int months = 0;
  int days = 5;

  final _yahooApi = YahooFinanceApi();
  FocusNode? autocomplete;
  bool _ownsSymbolController = true;

  static final _dateDisplay = DateFormat('dd MMM yyyy');

  @override
  void initState() {
    super.initState();
    purchasedAt.text = _dateDisplay.format(_purchasedDate);
    setStream();
  }

  @override
  void dispose() {
    if (_ownsSymbolController) symbol.dispose();
    amount.dispose();
    purchasedAt.dispose();
    price.dispose();
    quoteUnit.dispose();
    _yahooApi.dispose();
    super.dispose();
  }

  DateTime _requiredCandleStart() {
    final now = DateTime.now();
    return DateTime(now.year - years, now.month - months, now.day - days - 1);
  }

  Future<void> _syncVisibleRange({bool forceRefresh = false}) async {
    final tickerSymbol = canonicalMarketSymbol(symbol.text.split(' ').first);
    if (tickerSymbol.isEmpty) return;
    await syncCandles(
      tickerSymbol,
      requiredFrom: _requiredCandleStart(),
      forceRefresh: forceRefresh,
    );
  }

  void setStream() {
    if (symbol.text.isEmpty) return;

    final after = _requiredCandleStart();
    final marketSymbol = canonicalMarketSymbol(symbol.text.split(' ').first);
    const weekExpression = CustomExpression<String>(
      "STRFTIME('%Y-%m-%W', DATE(\"date\", 'unixepoch', 'localtime'))",
    );
    Iterable<Expression<Object>> groupBy = [
      marketDataDatabase.candles.date,
    ];
    if (years > 0 || months > 5) groupBy = [weekExpression];

    stream = (marketDataDatabase.selectOnly(marketDataDatabase.candles)
          ..addColumns([
            marketDataDatabase.candles.date,
            marketDataDatabase.candles.close,
            marketDataDatabase.candles.rawCurrency,
          ])
          ..where(
            marketDataDatabase.candles.symbol.equals(marketSymbol) &
                marketDataDatabase.candles.date.isBiggerOrEqualValue(after),
          )
          ..orderBy([
            OrderingTerm(
              expression: marketDataDatabase.candles.date,
              mode: OrderingMode.asc,
            ),
          ])
          ..groupBy(groupBy))
        .watch()
        .map(
          (results) => results
              .map(
                (result) => CandleTicker(
                  candle: CandlesCompanion(
                    date: Value(
                      result.read(marketDataDatabase.candles.date)!,
                    ),
                    close: Value(
                      result.read(marketDataDatabase.candles.close)!,
                    ),
                    rawCurrency: Value(
                      result.read(marketDataDatabase.candles.rawCurrency),
                    ),
                  ),
                ),
              )
              .toList(),
        );
    setState(() {});
  }

  Widget chartBuilder(
    BuildContext context,
    AsyncSnapshot<List<CandleTicker>> snapshot,
  ) {
    if (snapshot.hasError) return ErrorWidget(snapshot.error.toString());
    if (snapshot.data == null) return const SizedBox();
    if (snapshot.data!.isEmpty && !loading)
      return AppEmptyState(
        icon: Icons.search_off_rounded,
        title: context.l10n.text('No market data found'),
        message: context.l10n.text('Check the ticker symbol and try again.'),
        actionLabel: context.l10n.text('Try another ticker'),
        actionIcon: Icons.edit_rounded,
        onAction: () {
          symbol.clear();
          setState(() {});
        },
      );

    final candles =
        snapshot.data!.map((tickerCandle) => tickerCandle.candle).toList();
    if (candles.isEmpty) {
      return SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.35,
        child:
            loading ? const Center(child: CircularProgressIndicator()) : null,
      );
    }
    final tickerSymbol = canonicalMarketSymbol(symbol.text.split(' ').first);
    if (hasKnownQuoteCurrencyChange(tickerSymbol) &&
        candles.any((candle) => candle.rawCurrency.value == null)) {
      return const Text('Historical quote units need verification');
    }
    final nativePrices = [
      for (final candle in candles)
        candle.close.value /
            (candle.rawCurrency.value == null
                ? symbolCentDivisor(tickerSymbol)
                : quoteUnitDivisor(candle.rawCurrency.value!)),
    ];
    final spots = [
      for (var index = 0; index < nativePrices.length; index++)
        MarketLineChartPoint(
          index.toDouble(),
          nativePrices[index],
          column: index,
        ),
    ];
    final percentChange = safePercentChange(
      nativePrices.first,
      nativePrices.last,
    );

    return material.Column(
      children: [
        SizedBox(
          height:
              (MediaQuery.sizeOf(context).height * 0.30).clamp(180.0, 300.0),
          child: TickerLine(
            dates: candles.map((candle) => candle.date.value),
            spots: spots,
            nativeCurrency: _nativeCurrency,
          ),
        ),
        ListTile(
          leading: _changeIcon(context, percentChange),
          title: Text("${percentChange.toStringAsFixed(2)}%"),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    List<Widget> yearButtons = [];
    final yearOptions = [1, 2, 3, 5, 10];
    for (final option in yearOptions) {
      yearButtons.add(
        Tooltip(
          message: context.l10n.text('Show the last {count} years of prices', {
            'count': option,
          }),
          child: OutlinedButton(
            onPressed: () {
              setState(() {
                years = option;
                months = 0;
                days = 0;
              });
              setStream();
              runDetachedTask(
                _syncVisibleRange(),
                'Failed to backfill trade chart range',
              );
            },
            style: OutlinedButton.styleFrom(
              side: BorderSide(
                color: option == years
                    ? Theme.of(context).colorScheme.primary
                    : Colors.transparent,
              ),
            ),
            child: Text("${option}y"),
          ),
        ),
      );
    }

    List<Widget> monthButtons = [];
    final monthOptions = [1, 2, 3, 6];
    for (final option in monthOptions) {
      monthButtons.add(
        Tooltip(
          message: context.l10n.text('Show the last {count} months of prices', {
            'count': option,
          }),
          child: OutlinedButton(
            onPressed: () {
              setState(() {
                months = option;
                years = 0;
                days = 0;
              });
              setStream();
              runDetachedTask(
                _syncVisibleRange(),
                'Failed to backfill trade chart range',
              );
            },
            style: OutlinedButton.styleFrom(
              side: BorderSide(
                color: option == months
                    ? Theme.of(context).colorScheme.primary
                    : Colors.transparent,
              ),
            ),
            child: Text("${option}m"),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: adaptiveAppBar(context, title: context.l10n.text('Add trade')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Padding(
            padding: isDesktopLayout(context)
                ? desktopPagePadding
                : const EdgeInsets.all(16),
            child: material.Column(
              children: [
                Expanded(
                  child: ListView(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8.0),
                        child: Autocomplete<String>(
                          optionsBuilder:
                              (TextEditingValue textEditingValue) async {
                            final results = await _yahooApi.searchTickers(
                              textEditingValue.text,
                            );
                            return results.map(
                              (result) =>
                                  '${result.symbol} (${result.longname})',
                            );
                          },
                          initialValue: symbol.value,
                          onSelected: (value) async {
                            setStream();
                            setState(() {
                              loading = true;
                            });
                            final tickerSymbol = value.split(' ').first;
                            try {
                              await syncCandles(
                                tickerSymbol,
                                requiredFrom: _requiredCandleStart(),
                              );
                              await fetchSymbolCurrencyAndRate(tickerSymbol);
                              quoteUnit.text = rawCurrencyFromMetadata(
                                    await marketDataDatabase.readSymbolMetadata(
                                      canonicalMarketSymbol(tickerSymbol),
                                    ),
                                  ) ??
                                  '';
                            } catch (error, stackTrace) {
                              talker.handle(
                                error,
                                stackTrace,
                                'Failed to sync selected ticker',
                              );
                              if (context.mounted)
                                toast(context, error.toString());
                            } finally {
                              if (mounted) {
                                setState(() {
                                  loading = false;
                                  _nativeCurrency =
                                      symbolCurrency(tickerSymbol);
                                });
                              }
                            }

                            if (!mounted) return;
                            final results = await stream?.first;
                            if (!mounted || results == null || results.isEmpty)
                              return;
                            price.text = results.last.candle.close.value
                                .toStringAsFixed(2);
                          },
                          fieldViewBuilder: (
                            BuildContext context,
                            TextEditingController fieldTextEditingController,
                            FocusNode fieldFocusNode,
                            VoidCallback onFieldSubmitted,
                          ) {
                            if (!identical(
                              symbol,
                              fieldTextEditingController,
                            )) {
                              if (_ownsSymbolController) symbol.dispose();
                              symbol = fieldTextEditingController;
                              _ownsSymbolController = false;
                            }
                            autocomplete = fieldFocusNode;
                            Widget leading = const Padding(
                              padding: EdgeInsets.only(left: 16.0, right: 8.0),
                              child: Icon(Icons.search),
                            );

                            return SearchBar(
                              side: isDesktopLayout(context)
                                  ? const WidgetStatePropertyAll(
                                      BorderSide.none,
                                    )
                                  : null,
                              trailing: getTrailing,
                              controller: fieldTextEditingController,
                              leading: leading,
                              focusNode: fieldFocusNode,
                              hintText: context.l10n.text('Search...'),
                              onTap: () => selectAll(symbol),
                              textInputAction: TextInputAction.next,
                              onSubmitted: (text) async {
                                selectAll(amount);
                                symbol.text = text.toUpperCase();
                                setStream();

                                setState(() {
                                  loading = true;
                                });
                                final tickerSymbol = text.split(' ').first;
                                try {
                                  await syncCandles(
                                    tickerSymbol,
                                    requiredFrom: _requiredCandleStart(),
                                  );
                                  await fetchSymbolCurrencyAndRate(
                                    tickerSymbol,
                                  );
                                  quoteUnit.text = rawCurrencyFromMetadata(
                                        await marketDataDatabase
                                            .readSymbolMetadata(
                                          canonicalMarketSymbol(tickerSymbol),
                                        ),
                                      ) ??
                                      '';
                                } catch (error, stackTrace) {
                                  if (context.mounted)
                                    toast(context, error.toString());
                                  talker.handle(
                                    error,
                                    stackTrace,
                                    'Failed to sync entered ticker',
                                  );
                                } finally {
                                  if (mounted) {
                                    setState(() {
                                      loading = false;
                                      _nativeCurrency = symbolCurrency(
                                        tickerSymbol,
                                      );
                                    });
                                  }
                                }
                              },
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 12),
                      SegmentedButton<bool>(
                        segments: [
                          ButtonSegment(
                            value: false,
                            label: Text(context.l10n.text('Buy')),
                            icon: Icon(Icons.arrow_downward),
                          ),
                          ButtonSegment(
                            value: true,
                            label: Text(context.l10n.text('Sell')),
                            icon: Icon(Icons.arrow_upward),
                          ),
                        ],
                        selected: {_isSell},
                        onSelectionChanged: (selection) =>
                            setState(() => _isSell = selection.first),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: amount,
                        decoration: InputDecoration(
                          labelText: context.l10n.text('Amount'),
                        ),
                        onTap: () => selectAll(amount),
                        onSubmitted: (value) => selectAll(price),
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: price,
                        decoration: InputDecoration(
                          labelText: 'Price',
                        ),
                        onTap: () => selectAll(price),
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.next,
                        onSubmitted: (value) async {
                          if (autoSetPrice) return;
                          final enteredPrice =
                              double.tryParse(price.text.trim());
                          if (enteredPrice == null ||
                              !enteredPrice.isFinite ||
                              enteredPrice <= 0) {
                            return;
                          }
                          final tickerSymbol = canonicalMarketSymbol(
                            symbol.text.split(' ').first,
                          );
                          await syncCandles(
                            tickerSymbol,
                            requiredFrom: _purchasedDate.subtract(
                              const Duration(days: 7),
                            ),
                          );
                          final closest = await findClosestPrice(
                            enteredPrice,
                            tickerSymbol,
                          );

                          if (!mounted || closest == null) return;
                          setState(() {
                            _purchasedDate = closest.date;
                            purchasedAt.text =
                                _dateDisplay.format(closest.date);
                            autoSetCreated = true;
                          });
                        },
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: quoteUnit,
                        decoration: const InputDecoration(
                          labelText: 'Quote currency',
                        ),
                        textCapitalization: TextCapitalization.characters,
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: purchasedAt,
                        decoration: InputDecoration(
                          labelText: context.l10n.text('Trade date'),
                          suffixIcon: const Icon(Icons.today),
                        ),
                        readOnly: true,
                        onTap: () async {
                          final DateTime? date = await showDatePicker(
                            context: context,
                            initialDate: _purchasedDate,
                            firstDate: DateTime(0),
                            lastDate: DateTime.now(),
                          );
                          if (!mounted || date == null) return;
                          setState(() {
                            _purchasedDate = date;
                            purchasedAt.text = _dateDisplay.format(date);
                          });
                          setStream();

                          if (autoSetCreated) return;
                          final tickerSymbol = canonicalMarketSymbol(
                            symbol.text.split(' ').first,
                          );
                          await syncCandles(
                            tickerSymbol,
                            requiredFrom:
                                date.subtract(const Duration(days: 7)),
                          );
                          final closest =
                              await findClosestDate(date, tickerSymbol);
                          if (!mounted || closest == null) return;
                          setState(() {
                            price.text = closest.close.toStringAsFixed(2);
                            autoSetPrice = true;
                            _purchasedDate = closest.date;
                            purchasedAt.text =
                                _dateDisplay.format(closest.date);
                          });
                        },
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        children: [
                          Tooltip(
                            message: context.l10n.text(
                              'Show the last 5 days of prices',
                            ),
                            child: OutlinedButton(
                              onPressed: () {
                                setState(() {
                                  days = 5;
                                  years = 0;
                                  months = 0;
                                });
                                setStream();
                                runDetachedTask(
                                  _syncVisibleRange(),
                                  'Failed to backfill trade chart range',
                                );
                              },
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(
                                  color: days == 5
                                      ? Theme.of(context).colorScheme.primary
                                      : Colors.transparent,
                                ),
                              ),
                              child: const Text("5d"),
                            ),
                          ),
                          ...monthButtons,
                          ...yearButtons,
                        ],
                      ),
                      const SizedBox(height: 8),
                      StreamBuilder(stream: stream, builder: chartBuilder),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 728),
            child: Align(
              alignment: Alignment.centerRight,
              heightFactor: 1,
              child: FloatingActionButton.extended(
                onPressed: () async {
                  final tickerSymbol = symbol.text.trim().split(' ').first;
                  final qty = double.tryParse(amount.text.trim());
                  final enteredPrice = double.tryParse(price.text.trim());
                  if (tickerSymbol.isEmpty) {
                    toast(context, context.l10n.text('Enter a ticker symbol.'));
                    return;
                  }
                  if (qty == null || !qty.isFinite || qty <= 0) {
                    toast(
                      context,
                      context.l10n
                          .text('Enter a valid amount greater than zero.'),
                    );
                    return;
                  }
                  if (enteredPrice == null ||
                      !enteredPrice.isFinite ||
                      enteredPrice <= 0) {
                    toast(
                      context,
                      context.l10n
                          .text('Enter a valid price greater than zero.'),
                    );
                    return;
                  }

                  final name = symbol.text
                      .split(' ')
                      .sublist(1)
                      .join(' ')
                      .replaceAll(RegExp(r'\(|\)'), '');

                  final rawCurrency = quoteUnit.text.trim();
                  if (!RegExp(r'^[A-Za-z]{3}$').hasMatch(rawCurrency)) {
                    if (context.mounted) toast(context, 'Enter quote currency');
                    return;
                  }
                  late final double historicalRate;
                  try {
                    historicalRate = await historicalTradeUsdRate(
                      rawCurrency,
                      _purchasedDate,
                    );
                  } catch (error) {
                    if (context.mounted) {
                      toast(context, 'FX rate unavailable');
                    }
                    return;
                  }

                  if (!context.mounted) return;
                  final accountName =
                      context.read<AccountManager>().activeAccount;
                  final profileId =
                      await profileDataRepository.profileIdForName(accountName);
                  await profileDataRepository.addTrade(
                    profileId,
                    ProfileTradeWrite(
                      symbol: tickerSymbol,
                      name: name.isNotEmpty ? name : tickerSymbol,
                      quantity: _isSell ? -qty : qty,
                      price: enteredPrice,
                      tradeType: _isSell ? 'close' : 'open',
                      tradeDate: _purchasedDate,
                      rawCurrency: rawCurrency,
                      usdRateAtTrade: historicalRate,
                    ),
                  );

                  if (context.mounted) Navigator.of(context).pop();
                  runDetachedTask(
                    syncCandles(
                      tickerSymbol,
                      requiredFrom:
                          _purchasedDate.subtract(const Duration(days: 7)),
                    ),
                    'Failed to refresh candles after saving trade',
                  );
                },
                label: Text(context.l10n.text('Save')),
                icon: const Icon(Icons.save),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _changeIcon(BuildContext context, double percentChange) {
    if (percentChange.abs() < 0.005) {
      return Icon(
        Icons.remove,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );
    }
    return Icon(
      percentChange > 0 ? Icons.arrow_upward : Icons.arrow_downward,
      color: percentChange > 0
          ? financialGainColor(context)
          : financialLossColor(context),
    );
  }

  List<material.Widget> get getTrailing {
    return [
      StreamBuilder(
        stream: stream,
        builder: (context, snapshot) {
          if (snapshot.data == null) return const SizedBox();

          final enteredPrice = double.tryParse(price.text.trim());
          if (enteredPrice == null ||
              !enteredPrice.isFinite ||
              enteredPrice <= 0) {
            return const SizedBox();
          }
          final percentChange = safePercentChange(
            enteredPrice,
            snapshot.data?.lastOrNull?.candle.close.value ?? 0,
          );

          return material.Padding(
            padding: const EdgeInsets.only(right: 8.0),
            child: Row(
              children: [
                _changeIcon(context, percentChange),
                const SizedBox(width: 4),
                Text("${percentChange.toStringAsFixed(2)}%"),
              ],
            ),
          );
        },
      ),
    ];
  }
}
