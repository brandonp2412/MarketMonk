part of '../portfolio_page.dart';

class _DesktopPortfolioMetric extends StatelessWidget {
  final String label;
  final String value;
  final String? detail;
  final IconData icon;
  final Color? valueColor;
  final Key? valueKey;
  final Key? detailKey;

  const _DesktopPortfolioMetric({
    required this.label,
    required this.value,
    required this.icon,
    this.detail,
    this.valueColor,
    this.valueKey,
    this.detailKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Container(
        constraints: const BoxConstraints(minHeight: 104),
        padding: desktopMetricPadding,
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(desktopMetricRadius),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                icon,
                size: 21,
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    value,
                    key: valueKey,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: valueColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (detail != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      detail!,
                      key: detailKey,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: valueColor ?? theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DesktopAllocationRow extends StatelessWidget {
  final Color color;
  final String symbol;
  final String name;
  final double value;
  final double allocationPct;
  final PortfolioReturn? change;
  final bool selected;
  final VoidCallback onTap;

  const _DesktopAllocationRow({
    this.change,
    required this.color,
    required this.symbol,
    required this.name,
    required this.value,
    required this.allocationPct,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final manualCash = symbol.startsWith('cash:');
    final ticker = cashAllocationSymbol(symbol);
    return DesktopContextMenu(
      actionsBuilder: () => manualCash || symbol == 'CASH'
          ? Future.value(<DesktopMenuAction>[])
          : tickerContextActions(context, symbol),
      copyText:
          '$ticker $name ${fmtCurrency(value)} (${allocationPct.toStringAsFixed(2)}%)',
      copyLabel: context.l10n.text('Copy allocation'),
      child: Material(
        color: selected
            ? theme.colorScheme.secondaryContainer.withValues(alpha: 0.45)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              children: [
                Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(manualCash ? name : ticker),
                          if (manualCash)
                            Text(ticker, style: theme.textTheme.bodySmall)
                          else if (change case final change?)
                            Text(
                              '${change.percent >= 0 ? '+' : ''}${change.percent.toStringAsFixed(2)}% · ${change.gain >= 0 ? '+' : ''}${fmtCurrency(change.gain)}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: change.gain >= 0
                                    ? financialGainColor(context)
                                    : financialLossColor(context),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          fmtCurrency(value),
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        Text(
                          '${allocationPct.toStringAsFixed(1)}%',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DesktopReturnRow extends StatelessWidget {
  final Position position;
  final PortfolioReturn? periodReturn;
  final VoidCallback onTap;

  const _DesktopReturnRow({
    required this.position,
    required this.periodReturn,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final change = periodReturn?.percent ?? double.nan;
    final positive = change >= 0;
    final color =
        positive ? financialGainColor(context) : financialLossColor(context);
    final pnl = periodReturn?.gain ?? double.nan;

    return DesktopContextMenu(
      actionsBuilder: () => tickerContextActions(context, position.symbol),
      copyText:
          '${position.symbol} ${pnl.isFinite ? fmtCurrency(pnl) : 'Unavailable'}',
      copyLabel: 'Copy holding return',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: Key('desktop-return-${position.symbol}'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 13),
            child: Row(
              children: [
                Icon(
                  positive
                      ? Icons.trending_up_rounded
                      : Icons.trending_down_rounded,
                  size: 20,
                  color: color,
                ),
                const SizedBox(width: 11),
                Expanded(child: Text(position.symbol)),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      switch (true) {
                        _ when pnl.isFinite =>
                          (pnl >= 0 ? '+' : '') + fmtCurrency(pnl),
                        _ => 'Unavailable'
                      },
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: pnl >= 0
                            ? financialGainColor(context)
                            : financialLossColor(context),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    Text(
                      switch (true) {
                        _ when change.isFinite =>
                          '${positive ? '+' : ''}${change.toStringAsFixed(2)}%',
                        _ => '—'
                      },
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: color,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PieHeaderDelegate extends SliverPersistentHeaderDelegate {
  final Widget child;
  final double height;
  final Color backgroundColor;

  const _PieHeaderDelegate({
    required this.child,
    required this.height,
    required this.backgroundColor,
  });

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return ColoredBox(color: backgroundColor, child: child);
  }

  @override
  bool shouldRebuild(covariant _PieHeaderDelegate oldDelegate) =>
      child != oldDelegate.child ||
      backgroundColor != oldDelegate.backgroundColor;
}

// Use the same header geometry as the populated portfolio, even while
// loading or when a profile has no open positions.
class _UnavailablePortfolio extends StatelessWidget {
  const _UnavailablePortfolio({
    required this.profile,
    required this.onRefresh,
    required this.child,
  });

  final String profile;
  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final desktop = isDesktopLayout(context);
    return RefreshIndicator(
      triggerMode: RefreshIndicatorTriggerMode.anywhere,
      onRefresh: onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: desktop
                  ? const EdgeInsets.fromLTRB(32, 28, 32, 0)
                  : const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: desktop
                  ? DesktopPageHeader(
                      title: '$profile · ${context.l10n.text('Portfolio')}',
                      subtitle: ' ',
                      leading: const ProfilePicker(
                        key: Key('portfolio-profile-picker'),
                        allowCombined: true,
                      ),
                      actions: [
                        IconButton(
                          tooltip: context.l10n.text('Refresh'),
                          onPressed: () => runDetachedTask(
                            onRefresh(),
                            'Failed to refresh portfolio',
                          ),
                          icon: const Icon(Icons.refresh_rounded),
                        ),
                      ],
                    )
                  : _SummaryCard(
                      displayTotal: '—',
                      totalLabel: profile,
                      totalGain: double.nan,
                      totalGainPct: double.nan,
                      historyPending: true,
                    ),
            ),
          ),
          SliverFillRemaining(child: child),
        ],
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final String displayTotal;
  final String totalLabel;
  final double totalGain;
  final double totalGainPct;
  final bool historyPending;
  final Key valueKey;
  final VoidCallback? onExport;
  final VoidCallback? onShare;

  const _SummaryCard({
    required this.displayTotal,
    required this.totalLabel,
    required this.totalGain,
    required this.totalGainPct,
    required this.historyPending,
    this.onExport,
    this.onShare,
    this.valueKey = const Key('portfolio-total-value'),
  });

  @override
  Widget build(BuildContext context) {
    final gainColor = totalGain >= 0
        ? financialGainColor(context)
        : financialLossColor(context);
    final settings = context.watch<SettingsState>();
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Row(
          children: [
            ProfilePicker(
              allowCombined: true,
              key: const Key('portfolio-profile-picker'),
              onExport: onExport,
              onShare: _supportsFileSharing ? onShare : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    totalLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  Text(
                    displayTotal,
                    key: valueKey,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  Text(
                    switch (true) {
                      _ when historyPending => ' ',
                      _ => switch (true) {
                          _ when totalGain.isFinite =>
                            '${totalGain >= 0 ? '+' : ''}${fmtCurrency(totalGain)}'
                                '${totalGainPct.isFinite ? '  (${totalGainPct.toStringAsFixed(2)}%)' : ''}',
                          _ => '—'
                        }
                    },
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: gainColor),
                  ),
                ],
              ),
            ),
            if (settings.visibleCurrencies.length > 1)
              PopupMenuButton<String>(
                key: const Key('portfolio-currency-menu'),
                onSelected: (value) => runDetachedTask(
                  settings.setDisplayCurrency(value),
                  'Failed to change display currency',
                ),
                itemBuilder: (_) => [
                  for (final currencyCode in settings.visibleCurrencies)
                    CheckedPopupMenuItem(
                      value: currencyCode,
                      checked: currencyCode == settings.displayCurrency,
                      child: Text(currencyCode),
                    ),
                ],
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(settings.displayCurrency),
                    const Icon(Icons.arrow_drop_down),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _LegendTile extends StatelessWidget {
  final Color color;
  final String symbol;
  final String name;
  final double value;
  final double allocationPct;
  final double changePct;
  final double changeGain;
  final String? note;
  final bool isHighlighted;
  final VoidCallback onTap;

  const _LegendTile({
    this.note,
    required this.color,
    required this.symbol,
    required this.name,
    required this.value,
    required this.allocationPct,
    required this.changePct,
    required this.changeGain,
    required this.isHighlighted,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final manualCash = symbol.startsWith('cash:');
    final ticker = cashAllocationSymbol(symbol);
    return DesktopContextMenu(
      actionsBuilder: () => manualCash || symbol == 'CASH'
          ? Future.value(<DesktopMenuAction>[])
          : tickerContextActions(context, symbol),
      copyText:
          '$ticker $name ${fmtCurrency(value)} (${allocationPct.toStringAsFixed(2)}%)',
      copyLabel: context.l10n.text('Copy allocation'),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 0),
        minTileHeight: 76,
        onTap: onTap,
        selected: isHighlighted,
        leading: Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        title: Text(manualCash ? name : ticker),
        subtitle: Text(
          switch (true) {
            _ when manualCash => ticker,
            _ when note != null => note!,
            _ => switch (true) {
                _ when changePct.isFinite =>
                  '${changePct >= 0 ? '+' : ''}${changePct.toStringAsFixed(2)}%',
                _ => '—'
              }
          },
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: switch (true) {
                  _ when !changePct.isFinite =>
                    Theme.of(context).colorScheme.onSurfaceVariant,
                  _ => changePct >= 0
                      ? financialGainColor(context)
                      : financialLossColor(context)
                },
              ),
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              fmtCurrency(value),
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).textTheme.titleMedium?.color,
                  ),
            ),
            if (note == null)
              Text(
                switch (true) {
                  _ when changeGain.isFinite =>
                    '${changeGain >= 0 ? '+' : ''}${fmtCurrency(changeGain)}',
                  _ => '—'
                },
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: switch (true) {
                        _ when !changeGain.isFinite =>
                          Theme.of(context).colorScheme.onSurfaceVariant,
                        _ when changeGain >= 0 => financialGainColor(context),
                        _ => financialLossColor(context),
                      },
                    ),
              ),
          ],
        ),
      ),
    );
  }
}
