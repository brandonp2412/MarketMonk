import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:market_monk/accounts/account_manager.dart';
import 'package:market_monk/adaptive_layout.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/desktop_context_menu.dart';
import 'package:market_monk/desktop_trade_history.dart';
import 'package:market_monk/edit_ticker_page.dart';
import 'package:market_monk/empty_state.dart';
import 'package:market_monk/holdings/symbol_summary.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/l10n/app_localizations.dart';
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/temporal_currency_returns.dart';
import 'package:market_monk/utils.dart';
import 'package:provider/provider.dart';

class TradeHistoryPage extends StatefulWidget {
  final SymbolSummary summary;
  final VoidCallback? onClose;
  final Future<IbkrTradeHistory> Function(IbkrAccountConfig)?
      ibkrTradeHistoryLoader;

  const TradeHistoryPage({
    super.key,
    required this.summary,
    this.onClose,
    this.ibkrTradeHistoryLoader,
  });

  @override
  State<TradeHistoryPage> createState() => _TradeHistoryPageState();
}

class _TradeHistoryPageState extends State<TradeHistoryPage> {
  late final String _accountName;
  late Stream<List<Trade>> _tradesStream;
  late Stream<List<Trade>> _ibkrTradesStream;
  final Set<int> _selectedTradeIds = {};
  Map<DateTime, double> _temporalRates = {};
  String? _temporalRateKey;

  void _ensureTemporalRates(List<Trade> trades, String code) {
    final key = '$code:${trades.length}:'
        '${trades.fold<int>(0, (hash, t) => hash ^ t.id ^ t.tradeDate.millisecondsSinceEpoch ^ t.quantity.hashCode)}';
    if (_temporalRateKey == key) return;
    _temporalRateKey = key;
    _temporalRates = {};
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _temporalRateKey != key) return;
      runDetachedTask(
        () async {
          final rates = await loadTemporalTradeRates(trades, code);
          if (mounted && _temporalRateKey == key) {
            setState(() => _temporalRates = rates);
          }
        }(),
        'Failed to load dated trade exchange rates',
      );
    });
  }

  @override
  void initState() {
    super.initState();
    _accountName = context.read<AccountManager>().activeAccount;
    final config = context.read<AccountManager>().ibkrConfigFor(_accountName);
    _ibkrTradesStream = config.enabled && widget.summary.trades.isEmpty
        ? _loadBrokerTrades(config).asStream()
        : Stream.value(widget.summary.trades);
    _tradesStream =
        profileDataRepository.watchTradesForAccount(_accountName).map((trades) {
      final filtered = trades
          .where((trade) => trade.symbol == widget.summary.symbol)
          .toList()
        ..sort((a, b) => b.tradeDate.compareTo(a.tradeDate));
      return filtered;
    });
    runDetachedTask(
      fetchSymbolCurrencyAndRate(widget.summary.symbol).then((_) {
        if (mounted) setState(() {});
      }),
      'Failed to refresh trade-history currency metadata',
    );
  }

  Future<List<Trade>> _loadBrokerTrades(IbkrAccountConfig config) async {
    final history = await (widget.ibkrTradeHistoryLoader?.call(config) ??
        IbkrApiClient(config).fetchTradeHistory());
    if (!history.available) {
      throw StateError('IBKR transaction history is currently unavailable');
    }
    return tradesFromIbkr(history.trades)
        .where((trade) => trade.symbol == widget.summary.symbol)
        .toList()
      ..sort((a, b) => b.tradeDate.compareTo(a.tradeDate));
  }

  void _retryBrokerTrades() {
    final config = context.read<AccountManager>().ibkrConfigFor(_accountName);
    setState(() => _ibkrTradesStream = _loadBrokerTrades(config).asStream());
  }

  void _toggleTradeSelection(int id) {
    setState(() {
      if (!_selectedTradeIds.remove(id)) _selectedTradeIds.add(id);
    });
  }

  void _clearTradeSelection() => setState(_selectedTradeIds.clear);

  Future<void> _copyTrades(Iterable<Trade> trades) async {
    final text = trades.map(_tradeCopyText).join('\n');
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.text('Copied trades'))),
      );
    }
  }

  String _tradeCopyText(Trade trade) =>
      '${trade.symbol} ${trade.tradeType == 'open' ? 'BUY' : 'SELL'} '
      '${trade.quantity.abs()} @ ${fmtTradeNative(trade, trade.price)} · '
      '${DateFormat('yyyy-MM-dd').format(trade.tradeDate)}';

  Future<void> _confirmDeleteTrades(Set<int> ids) async {
    if (ids.isEmpty ||
        context.read<AccountManager>().ibkrConfigFor(_accountName).enabled) {
      return;
    }
    final count = ids.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          count == 1
              ? context.l10n.text('Delete trade?')
              : context.l10n.text('Delete {count} trades?', {'count': count}),
        ),
        content: Text(
          context.l10n.text(
            count == 1
                ? 'Delete this trade? This cannot be undone.'
                : 'Delete these trades? This cannot be undone.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.l10n.text('Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(context.l10n.text('Delete')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final profileId = await profileDataRepository.profileIdForName(
      _accountName,
    );
    await profileDataRepository.deleteTrades(profileId, ids);
    if (!mounted) return;
    setState(() => _selectedTradeIds.removeAll(ids));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          context.l10n.text('Deleted {count} trades', {'count': count}),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accounts = context.watch<AccountManager>();
    final ibkrManaged = accounts.ibkrConfigFor(_accountName).enabled;
    final cachedHistory = accounts.ibkrTradeHistoryCacheFor(_accountName);
    final cachedTrades = cachedHistory == null
        ? widget.summary.trades
        : (tradesFromIbkr(cachedHistory.trades)
            .where((trade) => trade.symbol == widget.summary.symbol)
            .toList()
          ..sort((a, b) => b.tradeDate.compareTo(a.tradeDate)));

    return StreamBuilder<List<Trade>>(
      stream: ibkrManaged ? _ibkrTradesStream : _tradesStream,
      builder: (context, snap) {
        final trades = snap.data ?? cachedTrades;
        final displayCode = context.watch<SettingsState>().displayCurrency;
        _ensureTemporalRates(trades, displayCode);
        final symbol = widget.summary.symbol;
        final centDiv = symbolCentDivisor(symbol);
        final cachedPosition = widget.summary.position;
        final position = ibkrManaged
            ? cachedPosition
            : computePositions(
                trades,
                {
                  if (cachedPosition != null)
                    symbol: cachedPosition.currentPrice * centDiv,
                },
                nativeCurrencies: {
                  if (cachedPosition != null)
                    symbol: cachedPosition.nativeCurrency,
                  if (cachedPosition == null &&
                      trades.any((trade) => trade.rawCurrency != null))
                    symbol: normalizedQuoteCurrency(
                      trades
                          .firstWhere((trade) => trade.rawCurrency != null)
                          .rawCurrency!,
                    ),
                },
              ).firstOrNull;
        final liveSummary = SymbolSummary(
          symbol: symbol,
          name: widget.summary.name,
          position: position,
          trades: trades,
          brokerTradeHistoryAvailable:
              widget.summary.brokerTradeHistoryAvailable,
        );
        double? totalRealizedUsd;
        if (displayCode == 'USD') {
          totalRealizedUsd = 0;
          for (final trade in trades) {
            final amount = verifiedTradeAmountUsd(trade, trade.realizedPL);
            if (amount == null) {
              totalRealizedUsd = null;
              break;
            }
            totalRealizedUsd = totalRealizedUsd! + amount;
          }
        } else {
          totalRealizedUsd = temporalRealizedTradeGain(
            trades: trades,
            displayCurrency: displayCode,
            ratesByDate: _temporalRates,
          );
        }
        final temporal = position == null
            ? null
            : temporalOpenHoldingReturn(
                position: position,
                trades: trades,
                displayCurrency: displayCode,
                ratesByDate: _temporalRates,
              );
        final unrealizedPL = temporal?.gain;
        final realizedToday = liveSummary.realizedTodayUsd();
        final totalGain = totalRealizedUsd == null ||
                (position != null && unrealizedPL == null)
            ? null
            : totalRealizedUsd + (unrealizedPL ?? 0);

        return Scaffold(
          appBar: isDesktopLayout(context)
              ? null
              : AppBar(
                  leading: widget.onClose == null
                      ? null
                      : IconButton(
                          key: const Key('embedded-trade-history-back'),
                          tooltip: context.l10n.text('Back'),
                          icon: const Icon(Icons.arrow_back_rounded),
                          onPressed: widget.onClose,
                        ),
                  title: Text(
                    switch (true) {
                      _
                          when _selectedTradeIds.isNotEmpty &&
                              !isDesktopLayout(context) =>
                        context.l10n.text('{count} selected', {
                          'count': _selectedTradeIds.length,
                        }),
                      _ when isDesktopLayout(context) =>
                        context.l10n.text('Trade History'),
                      _ => context.l10n.text('{symbol} — History', {
                          'symbol': widget.summary.symbol,
                        }),
                    },
                  ),
                  actions: [
                    if (_selectedTradeIds.isNotEmpty &&
                        !isDesktopLayout(context)) ...[
                      IconButton(
                        key: const Key('trade-select-all'),
                        tooltip: context.l10n.text('Select all'),
                        icon: const Icon(Icons.done_all_rounded),
                        onPressed: () => setState(() {
                          if (trades.isNotEmpty &&
                              trades.every(
                                (trade) => _selectedTradeIds.contains(trade.id),
                              )) {
                            _selectedTradeIds.clear();
                          } else {
                            _selectedTradeIds
                                .addAll(trades.map((trade) => trade.id));
                          }
                        }),
                      ),
                      IconButton(
                        key: const Key('trade-copy-selected'),
                        tooltip: context.l10n.text('Copy selected trades'),
                        icon: const Icon(Icons.copy_outlined),
                        onPressed: () => _copyTrades(
                          trades.where(
                            (trade) => _selectedTradeIds.contains(trade.id),
                          ),
                        ),
                      ),
                      if (!ibkrManaged)
                        IconButton(
                          key: const Key('trade-delete-selected'),
                          tooltip: context.l10n.text('Delete selected trades'),
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _confirmDeleteTrades(
                            Set<int>.of(_selectedTradeIds),
                          ),
                        ),
                      IconButton(
                        key: const Key('trade-cancel-selection'),
                        tooltip: context.l10n.text('Cancel selection'),
                        icon: const Icon(Icons.close),
                        onPressed: _clearTradeSelection,
                      ),
                    ],
                    if (_selectedTradeIds.isEmpty &&
                        !ibkrManaged &&
                        !isDesktopLayout(context))
                      IconButton(
                        icon: const Icon(Icons.add),
                        tooltip: context.l10n.text('Add trade'),
                        onPressed: () => Navigator.push(
                          context,
                          adaptivePageRoute(
                            context,
                            builder: (_) =>
                                EditTickerPage(symbol: widget.summary.symbol),
                          ),
                        ),
                      ),
                  ],
                ),
          body: SafeArea(
            child: isDesktopLayout(context)
                ? DesktopTradeHistory(
                    onBack: widget.onClose,
                    symbol: symbol,
                    name: widget.summary.name,
                    position: position,
                    temporalReturn: temporal,
                    trades: trades,
                    totalRealizedUsd: totalRealizedUsd,
                    realizedToday: realizedToday,
                    totalGain: totalGain,
                    hasImportedRealized: trades.any(
                      (trade) => trade.realizedPL != 0,
                    ),
                    brokerManaged: ibkrManaged,
                    emptyState: _buildEmptyHistoryState(
                      context,
                      snap,
                      ibkrManaged,
                      cachedHistory != null,
                    ),
                    onAddTrade: () => Navigator.push(
                      context,
                      adaptivePageRoute(
                        context,
                        builder: (_) => EditTickerPage(symbol: symbol),
                      ),
                    ),
                    onEditTrade: _editTrade,
                    onDeleteTrade: _confirmDeleteTrade,
                    onDeleteTrades: _confirmDeleteTrades,
                  )
                : ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 16,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.summary.name,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              const SizedBox(height: 12),
                              if (position != null) ...[
                                _SummaryRow(
                                  label: context.l10n.text('Shares held'),
                                  value: position.netShares.toStringAsFixed(4),
                                ),
                                _SummaryRow(
                                  label: context.l10n.text('Avg cost'),
                                  value: temporal == null
                                      ? '—'
                                      : fmtCurrency(
                                          temporal.basis / position.netShares,
                                        ),
                                ),
                                _SummaryRow(
                                  label: context.l10n.text('Current value'),
                                  // currentValue is already in USD (Position converts).
                                  value: fmtCurrency(position.currentValue),
                                ),
                                _SummaryRow(
                                  label: context.l10n.text('Unrealized P/L'),
                                  value: unrealizedPL == null
                                      ? '—'
                                      : '${unrealizedPL >= 0 ? '+' : ''}${fmtCurrency(unrealizedPL)}'
                                          ' (${temporal!.percent.toStringAsFixed(2)}%)',
                                  color: unrealizedPL == null
                                      ? null
                                      : unrealizedPL >= 0
                                          ? financialGainColor(context)
                                          : financialLossColor(context),
                                ),
                              ],
                              if (realizedToday != null)
                                _SummaryRow(
                                  label: context.l10n.text(
                                    'Realized P/L today',
                                  ),
                                  value:
                                      '${realizedToday >= 0 ? '+' : ''}${fmtCurrency(realizedToday)}',
                                  color: realizedToday >= 0
                                      ? financialGainColor(context)
                                      : financialLossColor(context),
                                ),
                              if (trades.any(
                                (trade) => trade.realizedPL != 0,
                              )) ...[
                                _SummaryRow(
                                  label: context.l10n.text(
                                    'Imported realized P/L',
                                  ),
                                  value: totalRealizedUsd == null
                                      ? '—'
                                      : '${totalRealizedUsd >= 0 ? '+' : ''}${fmtCurrency(totalRealizedUsd)}',
                                  color: switch (true) {
                                    _ when totalRealizedUsd == null => null,
                                    _ when totalRealizedUsd >= 0 =>
                                      financialGainColor(context),
                                    _ => financialLossColor(context),
                                  },
                                ),
                              ],
                              if (position != null || trades.isNotEmpty)
                                _SummaryRow(
                                  label: context.l10n.text('Total gain'),
                                  // totalGain is in USD (both components converted above).
                                  value: totalGain == null
                                      ? '—'
                                      : '${totalGain >= 0 ? '+' : ''}${fmtCurrency(totalGain)}',
                                  color: switch (true) {
                                    _ when totalGain == null => null,
                                    _ when totalGain >= 0 =>
                                      financialGainColor(context),
                                    _ => financialLossColor(context),
                                  },
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (trades.isNotEmpty) ...[
                        Text(
                          context.l10n.text('Trade History'),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        ...trades.map(
                          (trade) => DesktopContextMenu(
                            actions: [
                              if (!ibkrManaged) ...[
                                DesktopMenuAction(
                                  context.l10n.text('Edit trade'),
                                  () => runDetachedTask(
                                    _editTrade(trade),
                                    'Failed to edit trade',
                                  ),
                                  icon: Icons.edit_rounded,
                                ),
                                DesktopMenuAction(
                                  context.l10n.text('Delete trade'),
                                  () => runDetachedTask(
                                    _confirmDeleteTrade(trade),
                                    'Failed to delete trade',
                                  ),
                                  icon: Icons.delete_rounded,
                                ),
                              ],
                            ],
                            copyText:
                                '${trade.symbol} ${trade.tradeType == 'open' ? 'BUY' : 'SELL'} ${trade.quantity.abs()} @ ${fmtTradeNative(trade, trade.price)} · ${DateFormat('yyyy-MM-dd').format(trade.tradeDate)}',
                            copyLabel: context.l10n.text('Copy trade'),
                            child: _TradeTile(
                              trade: trade,
                              selecting: _selectedTradeIds.isNotEmpty,
                              selected: _selectedTradeIds.contains(trade.id),
                              onTap: () => _selectedTradeIds.isNotEmpty
                                  ? _toggleTradeSelection(trade.id)
                                  : _showTradeActions(trade, ibkrManaged),
                              onLongPress: () =>
                                  _toggleTradeSelection(trade.id),
                              onMore:
                                  ibkrManaged || _selectedTradeIds.isNotEmpty
                                      ? null
                                      : () => _showTradeActions(trade, false),
                            ),
                          ),
                        ),
                      ] else
                        SizedBox(
                          height: 300,
                          child: _buildEmptyHistoryState(
                            context,
                            snap,
                            ibkrManaged,
                            cachedHistory != null,
                          ),
                        ),
                    ],
                  ),
          ),
        );
      },
    );
  }

  Widget _buildEmptyHistoryState(
    BuildContext context,
    AsyncSnapshot<List<Trade>> snapshot,
    bool brokerManaged,
    bool hasCachedHistory,
  ) {
    if (brokerManaged &&
        !hasCachedHistory &&
        snapshot.connectionState == ConnectionState.waiting) {
      return const Center(child: CircularProgressIndicator());
    }

    return AppEmptyState(
      icon: Icons.history_rounded,
      title: context.l10n.text(
        snapshot.hasError
            ? 'IBKR trade history unavailable'
            : 'No trade history yet',
      ),
      message: snapshot.hasError
          ? context.l10n.text('Could not load IBKR trade history.')
          : null,
      actionLabel: switch (true) {
        _ when (brokerManaged) && (snapshot.hasError) =>
          context.l10n.text('Retry'),
        _ when (brokerManaged) => null,
        _ => context.l10n.text('Add trade'),
      },
      actionIcon: brokerManaged ? Icons.refresh : Icons.add_rounded,
      onAction: switch (true) {
        _ when (brokerManaged) && (snapshot.hasError) => _retryBrokerTrades,
        _ when (brokerManaged) => null,
        _ => () => Navigator.push(
              context,
              adaptivePageRoute(
                context,
                builder: (_) => EditTickerPage(symbol: widget.summary.symbol),
              ),
            ),
      },
    );
  }

  void _showTradeActions(Trade trade, bool ibkrManaged) {
    runDetachedTask(
      showModalBottomSheet<void>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(_tradeCopyText(trade)),
                subtitle: Text(
                  DateFormat('dd MMM yyyy').format(trade.tradeDate),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.copy_outlined),
                title: Text(context.l10n.text('Copy trade')),
                onTap: () {
                  Navigator.pop(ctx);
                  runDetachedTask(_copyTrades([trade]), 'Failed to copy trade');
                },
              ),
              if (!ibkrManaged) ...[
                ListTile(
                  leading: const Icon(Icons.edit),
                  title: Text(context.l10n.text('Edit trade')),
                  onTap: () {
                    Navigator.pop(ctx);
                    runDetachedTask(_editTrade(trade), 'Failed to edit trade');
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: Text(context.l10n.text('Delete trade')),
                  onTap: () {
                    Navigator.pop(ctx);
                    runDetachedTask(
                      _confirmDeleteTrade(trade),
                      'Failed to delete trade',
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
      'Failed to show trade actions',
    );
  }

  Future<void> _editTrade(Trade trade) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _EditTradeDialog(trade: trade, accountName: _accountName),
    );
  }

  Future<void> _confirmDeleteTrade(Trade trade) =>
      _confirmDeleteTrades({trade.id});
}

class _SummaryRow extends StatelessWidget {
  final String label;
  final String value;
  final Color? color;

  const _SummaryRow({required this.label, required this.value, this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Flexible(
            child: Text(label, style: Theme.of(context).textTheme.bodyMedium),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

class _TradeTile extends StatelessWidget {
  final Trade trade;
  final bool selecting;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback? onMore;

  const _TradeTile({
    required this.trade,
    required this.selecting,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    this.onMore,
  });

  @override
  Widget build(BuildContext context) {
    final isBuy = trade.tradeType == 'open';
    final dateStr = DateFormat('dd MMM yyyy').format(trade.tradeDate);
    final qty = trade.quantity.abs();
    final total = (qty * trade.price).abs();

    return Card(
      key: ValueKey('trade-tile-${trade.id}'),
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        selected: selected,
        selectedTileColor: Theme.of(context)
            .colorScheme
            .primaryContainer
            .withValues(alpha: 0.18),
        onTap: onTap,
        onLongPress: onLongPress,
        leading: SizedBox(
          width: 40,
          height: 40,
          child: selecting
              ? Center(
                  child: Checkbox(
                    value: selected,
                    onChanged: (_) => onTap(),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                )
              : CircleAvatar(
                  backgroundColor: isBuy
                      ? financialGainColor(context).withValues(alpha: 0.15)
                      : financialLossColor(context).withValues(alpha: 0.15),
                  child: Icon(
                    isBuy ? Icons.arrow_downward : Icons.arrow_upward,
                    color: isBuy
                        ? financialGainColor(context)
                        : financialLossColor(context),
                    size: 18,
                  ),
                ),
        ),
        title: Text(
          isBuy ? context.l10n.text('BUY') : context.l10n.text('SELL'),
          style: TextStyle(
            color: isBuy
                ? financialGainColor(context)
                : financialLossColor(context),
            fontSize: 13,
          ),
        ),
        subtitle: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                '${qty.toStringAsFixed(4)} @ ${fmtTradeNative(trade, trade.price)}'),
            Text(dateStr),
          ],
        ),
        isThreeLine: true,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(fmtTradeNative(trade, total)),
                if (!isBuy && trade.realizedPL != 0)
                  Text(
                    '${trade.realizedPL >= 0 ? '+' : ''}${fmtTradeNative(trade, trade.realizedPL)}',
                    style: TextStyle(
                      fontSize: 11,
                      color: trade.realizedPL >= 0
                          ? financialGainColor(context)
                          : financialLossColor(context),
                    ),
                  ),
              ],
            ),
            if (onMore != null)
              IconButton(
                key: Key('trade-actions-${trade.id}'),
                tooltip: context.l10n.text('Edit trade'),
                onPressed: onMore,
                icon: const Icon(Icons.more_vert_rounded),
              ),
          ],
        ),
      ),
    );
  }
}

class _EditTradeDialog extends StatefulWidget {
  final Trade trade;
  final String accountName;

  const _EditTradeDialog({required this.trade, required this.accountName});

  @override
  State<_EditTradeDialog> createState() => _EditTradeDialogState();
}

class _EditTradeDialogState extends State<_EditTradeDialog> {
  late bool _isBuy;
  late TextEditingController _qty;
  late TextEditingController _price;
  late TextEditingController _realizedPL;
  late TextEditingController _rawCurrency;
  late DateTime _tradeDate;

  @override
  void initState() {
    super.initState();
    _isBuy = widget.trade.tradeType == 'open';
    _qty = TextEditingController(
      text: widget.trade.quantity.abs().toStringAsFixed(4),
    );
    _price = TextEditingController(text: widget.trade.price.toStringAsFixed(2));
    _realizedPL = TextEditingController(
      text: widget.trade.realizedPL.toStringAsFixed(2),
    );
    _rawCurrency = TextEditingController(text: widget.trade.rawCurrency ?? '');
    _tradeDate = widget.trade.tradeDate;
  }

  @override
  void dispose() {
    _qty.dispose();
    _price.dispose();
    _realizedPL.dispose();
    _rawCurrency.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _tradeDate,
      firstDate: DateTime(1970),
      lastDate: DateTime.now(),
    );
    if (picked != null) setState(() => _tradeDate = picked);
  }

  Future<void> _save() async {
    final qty = double.tryParse(_qty.text);
    final price = double.tryParse(_price.text);
    final realizedPL = double.tryParse(_realizedPL.text) ?? 0.0;
    if (qty == null || qty <= 0 || price == null || price <= 0) return;

    final rawCurrency = _rawCurrency.text.trim();
    if (!RegExp(r'^[A-Za-z]{3}$').hasMatch(rawCurrency)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Confirm the original quote unit first')),
      );
      return;
    }
    late final double rate;
    try {
      rate = await historicalTradeUsdRate(rawCurrency, _tradeDate);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('FX rate unavailable')),
        );
      }
      return;
    }
    final profileId = await profileDataRepository.profileIdForName(
      widget.accountName,
    );
    await profileDataRepository.updateTrade(
      profileId: profileId,
      tradeId: widget.trade.id,
      quantity: _isBuy ? qty : -qty,
      price: price,
      tradeType: _isBuy ? 'open' : 'close',
      tradeDate: _tradeDate,
      realizedPL: realizedPL,
      rawCurrency: rawCurrency,
      usdRateAtTrade: rate,
    );

    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final dateStr = DateFormat('dd MMM yyyy').format(_tradeDate);

    return AlertDialog(
      title: Text(context.l10n.text('Edit trade')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(
                  value: true,
                  label: Text(context.l10n.text('Buy')),
                ),
                ButtonSegment(
                  value: false,
                  label: Text(context.l10n.text('Sell')),
                ),
              ],
              selected: {_isBuy},
              onSelectionChanged: (selection) =>
                  setState(() => _isBuy = selection.first),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _qty,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: context.l10n.text('Quantity'),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _price,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: context.l10n.text('Price'),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _rawCurrency,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: 'Quote currency',
                border: OutlineInputBorder(),
              ),
            ),
            if (!_isBuy) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _realizedPL,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                  signed: true,
                ),
                decoration: InputDecoration(
                  labelText: context.l10n.text('Realized P/L'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.l10n.text('Trade date')),
              subtitle: Text(dateStr),
              trailing: const Icon(Icons.calendar_today),
              onTap: _pickDate,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.text('Cancel')),
        ),
        FilledButton(onPressed: _save, child: Text(context.l10n.text('Save'))),
      ],
    );
  }
}
