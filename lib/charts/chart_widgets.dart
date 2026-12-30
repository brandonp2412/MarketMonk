import 'dart:async';

import 'package:drift/drift.dart' hide Column;
import 'package:material_ui/material_ui.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/intraday_market_data.dart';
import 'package:market_monk/l10n/app_localizations.dart';
import 'package:market_monk/market_data_store.dart';
import 'package:market_monk/utils.dart';

/// A chip-styled action button (no toggle state, always consistent border).
class ChartActionChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const ChartActionChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      height: 40,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colorScheme.outline.withValues(alpha: 0.3),
          width: 1,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(fontSize: 13, color: colorScheme.onSurface),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The chart period picker: a scrollable Material [TabBar] of period labels.
///
/// [selectedIndex] is null for a custom range, which hides the indicator.
class ChartPeriodTabs extends StatefulWidget {
  final List<String> labels;
  final int? selectedIndex;
  final ValueChanged<int> onSelected;

  const ChartPeriodTabs({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onSelected,
  });

  @override
  State<ChartPeriodTabs> createState() => _ChartPeriodTabsState();
}

class _ChartPeriodTabsState extends State<ChartPeriodTabs>
    with SingleTickerProviderStateMixin {
  late TabController _controller = _newController();

  TabController _newController() => TabController(
        length: widget.labels.length,
        initialIndex: widget.selectedIndex ?? 0,
        vsync: this,
      );

  @override
  void didUpdateWidget(ChartPeriodTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.labels.length != widget.labels.length) {
      _controller.dispose();
      _controller = _newController();
    } else if (widget.selectedIndex != null &&
        widget.selectedIndex != _controller.index) {
      _controller.animateTo(widget.selectedIndex!);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TabBar(
        controller: _controller,
        isScrollable: true,
        tabAlignment: TabAlignment.center,
        dividerHeight: 0,
        indicator: widget.selectedIndex == null ? const BoxDecoration() : null,
        labelColor: widget.selectedIndex == null
            ? Theme.of(context).colorScheme.onSurfaceVariant
            : null,
        onTap: widget.onSelected,
        tabs: [
          for (final label in widget.labels)
            Tab(key: Key('chart-period-$label'), text: label),
        ],
      );
}

/// A small card showing a favorited symbol's latest price and selected period change,
/// used in the favorites row on the portfolio landing view.
class FavoriteChartCard extends StatelessWidget {
  // Price (11) + gap (8) + percent change (10), so the empty state
  // matches the filled state and the card height never shifts.
  static const double _valueHeight = 29;

  final String symbol;
  final String displayName;
  final DateTime periodStart;
  final int periodDays;
  final (DateTime, DateTime)? visibleRange;
  final bool intraday;
  final IntradaySeries? intradaySeries;
  final bool isActive;
  final bool selected;
  final bool focused;
  final Color selectionColor;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  /// Shows only the name and period change in a Material chip, for the
  /// favorites that sit inside the mobile search bar.
  final bool compact;

  const FavoriteChartCard({
    super.key,
    required this.symbol,
    required this.displayName,
    required this.periodStart,
    required this.periodDays,
    this.visibleRange,
    required this.intraday,
    this.intradaySeries,
    required this.isActive,
    required this.selected,
    this.focused = false,
    required this.selectionColor,
    required this.onTap,
    required this.onLongPress,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final stream = switch (true) {
      _ when isActive && !intraday => (marketDataDatabase.candles.select()
            ..where(
              (candle) =>
                  candle.symbol.equals(canonicalMarketSymbol(symbol)) &
                  candle.date.isBiggerThanValue(periodStart),
            )
            ..orderBy([
              (candle) => OrderingTerm(
                    expression: candle.date,
                    mode: OrderingMode.desc,
                  ),
            ])
            ..limit(periodDays > 0 ? periodDays : -1))
          .watch(),
      _ => const Stream<List<StoredCandle>>.empty()
    };

    final candleStream = intraday
        ? Stream.value([
            for (final bar
                in intradaySeries?.candles.reversed ?? <IbkrHistoricalCandle>[])
              StoredCandle(
                symbol: canonicalMarketSymbol(symbol),
                date: bar.date.toLocal(),
                open: bar.open,
                high: bar.high,
                low: bar.low,
                close: bar.close,
                adjClose: bar.close,
                volume: bar.volume,
              ),
          ])
        : stream;
    if (compact) {
      return Semantics(
        key: Key('chart-favorite-$symbol'),
        button: true,
        selected: selected,
        focused: focused,
        child: GestureDetector(
          onLongPress: onLongPress,
          child: FilterChip(
            selected: selected || focused,
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onSelected: (_) => onTap(),
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(displayName),
                StreamBuilder<List<StoredCandle>>(
                  stream: candleStream,
                  builder: (context, snapshot) {
                    final pct = _periodChange(snapshot.data);
                    if (pct == null) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(2)}%',
                        style: Theme.of(context).textTheme.labelSmall!.copyWith(
                              color: pct >= 0
                                  ? financialGainColor(context)
                                  : financialLossColor(context),
                            ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Semantics(
      key: Key('chart-favorite-$symbol'),
      button: true,
      selected: selected,
      focused: focused,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        width: 108,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: selected ? selectionColor.withValues(alpha: 0.10) : null,
          border: Border.all(
            color: switch (true) {
              _ when focused => colorScheme.primary,
              _ => selected
                  ? selectionColor
                  : colorScheme.outline.withValues(alpha: 0.3)
            },
            width: focused || selected ? 2 : 1,
          ),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          displayName,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (selected)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 14,
                          color: selectionColor,
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  StreamBuilder<List<StoredCandle>>(
                    stream: candleStream,
                    builder: (context, snapshot) {
                      final candles = snapshot.data;
                      if (candles == null || candles.isEmpty) {
                        return const SizedBox(height: _valueHeight, width: 14);
                      }
                      final range = visibleRange;
                      final visibleCandles = range == null
                          ? candles
                          : candles
                              .where(
                                (candle) =>
                                    !candle.date.isBefore(range.$1) &&
                                    !candle.date.isAfter(range.$2),
                              )
                              .toList();
                      if (visibleCandles.isEmpty) {
                        return const SizedBox(height: _valueHeight, width: 14);
                      }
                      final price = visibleCandles.first.close /
                          candleCentDivisor(visibleCandles.first);
                      final pct = visibleCandles.length > 1
                          ? safePercentChange(
                              visibleCandles.last.close,
                              visibleCandles.first.close,
                            )
                          : null;
                      final changeColor = (pct ?? 0) >= 0
                          ? financialGainColor(context)
                          : financialLossColor(context);
                      return SizedBox(
                        height: _valueHeight,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              fmtNativeCurrency(price, symbolCurrency(symbol)),
                              style: const TextStyle(fontSize: 11, height: 1),
                            ),
                            const SizedBox(height: 8),
                            if (pct != null)
                              Text(
                                '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(2)}%',
                                style: TextStyle(
                                  fontSize: 10,
                                  height: 1,
                                  color: changeColor,
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

extension on FavoriteChartCard {
  double? _periodChange(List<StoredCandle>? candles) {
    if (candles == null || candles.length < 2) return null;
    final range = visibleRange;
    final visible = range == null
        ? candles
        : candles
            .where(
              (candle) =>
                  !candle.date.isBefore(range.$1) &&
                  !candle.date.isAfter(range.$2),
            )
            .toList();
    if (visible.length < 2) return null;
    return safePercentChange(visible.last.close, visible.first.close);
  }
}

class RenameFavoriteDialog extends StatefulWidget {
  const RenameFavoriteDialog({super.key, required this.currentName});

  final String currentName;

  @override
  State<RenameFavoriteDialog> createState() => _RenameFavoriteDialogState();
}

class _RenameFavoriteDialogState extends State<RenameFavoriteDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.currentName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.l10n.text('Rename favorite')),
      content: TextField(
        controller: _controller,
        decoration: InputDecoration(labelText: context.l10n.text('Name')),
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        onSubmitted: (value) => Navigator.pop(context, value.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.text('Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: Text(context.l10n.text('Rename')),
        ),
      ],
    );
  }
}
