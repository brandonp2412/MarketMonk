import 'dart:async';

import 'package:drift/drift.dart' hide Column;
import 'package:material_ui/material_ui.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/intraday_market_data.dart';
import 'package:market_monk/l10n/app_localizations.dart';
import 'package:market_monk/market_data_store.dart';
import 'package:market_monk/utils.dart';

/// A chip button styled after Flexify's DaySelector — animated border
/// highlights the selected state.
class ChartPeriodChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const ChartPeriodChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      height: 40,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: selected
              ? colorScheme.primary.withValues(alpha: 0.7)
              : colorScheme.outline.withValues(alpha: 0.3),
          width: selected ? 2 : 1,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Center(
              child: AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 200),
                style: TextStyle(color: colorScheme.onSurface, fontSize: 13),
                child: Text(label),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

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

/// A compact bordered chip that sizes itself to its label and values.
class ChartValueChip extends StatelessWidget {
  static const double valueHeight = 25;
  static const double height = 56;

  /// Row height for chips, grown with the user's text size.
  static double heightOf(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return height -
        12 -
        valueHeight +
        scaler.scale(12) +
        valueHeightOf(context);
  }

  /// Height of the value lines, grown with the user's text size.
  static double valueHeightOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(valueHeight);

  final String label;
  final Widget values;
  final bool selected;
  final bool focused;
  final Color selectionColor;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const ChartValueChip({
    super.key,
    required this.label,
    required this.values,
    required this.selected,
    this.focused = false,
    required this.selectionColor,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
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
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w400,
                          ),
                        ),
                      ),
                      if (selected) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.check_circle_rounded,
                          size: 12,
                          color: selectionColor,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  values,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The value and period change lines shown inside a [ChartValueChip].
class ChartChipValues extends StatelessWidget {
  final String value;
  final double? percent;

  const ChartChipValues({super.key, required this.value, this.percent});

  @override
  Widget build(BuildContext context) {
    final pct = percent;
    final changeColor = switch (true) {
      _ when pct == null || pct.abs() < 0.005 =>
        Theme.of(context).colorScheme.onSurfaceVariant,
      _ => pct > 0 ? financialGainColor(context) : financialLossColor(context)
    };
    return SizedBox(
      height: ChartValueChip.valueHeightOf(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value, style: const TextStyle(fontSize: 11, height: 1)),
          const SizedBox(height: 4),
          if (pct != null)
            Text(
              '${pct > 0 ? '+' : ''}${pct.abs() < 0.005 ? '0.00' : pct.toStringAsFixed(2)}%',
              style: TextStyle(fontSize: 10, height: 1, color: changeColor),
            ),
        ],
      ),
    );
  }
}

/// A small card showing a favorited symbol's latest price and selected period change,
/// used in the favorites row on the portfolio landing view.
class FavoriteChartCard extends StatelessWidget {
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
  });

  @override
  Widget build(BuildContext context) {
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

    return Semantics(
      key: Key('chart-favorite-$symbol'),
      button: true,
      selected: selected,
      focused: focused,
      child: ChartValueChip(
        label: displayName,
        selected: selected,
        focused: focused,
        selectionColor: selectionColor,
        onTap: onTap,
        onLongPress: onLongPress,
        values: StreamBuilder<List<StoredCandle>>(
          stream: intraday
              ? Stream.value([
                  for (final bar in intradaySeries?.candles.reversed ??
                      <IbkrHistoricalCandle>[])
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
              : stream,
          builder: (context, snapshot) {
            final candles = snapshot.data;
            if (candles == null || candles.isEmpty) {
              return SizedBox(
                height: ChartValueChip.valueHeightOf(context),
                width: 14,
              );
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
              return SizedBox(
                height: ChartValueChip.valueHeightOf(context),
                width: 14,
              );
            }
            final price = visibleCandles.first.close /
                candleCentDivisor(visibleCandles.first);
            final pct = visibleCandles.length > 1
                ? safePercentChange(
                    visibleCandles.last.close,
                    visibleCandles.first.close,
                  )
                : null;
            return ChartChipValues(
              value: fmtNativeCurrency(price, symbolCurrency(symbol)),
              percent: pct,
            );
          },
        ),
      ),
    );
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
