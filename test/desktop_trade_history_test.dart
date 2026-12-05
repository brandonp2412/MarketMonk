import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/desktop_context_menu.dart';
import 'package:market_monk/desktop_trade_history.dart';
import 'package:market_monk/vi_navigation.dart';

void main() {
  testWidgets('desktop trade history filters and sorts transaction rows',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final trades = [
      Trade(
        id: 1,
        symbol: 'VOO',
        name: 'Vanguard S&P 500',
        quantity: 3,
        price: 100,
        tradeType: 'open',
        tradeDate: DateTime(2026, 10, 1),
        realizedPL: 0,
        commission: 0.5,
        rawCurrency: 'USD',
      ),
      Trade(
        id: 2,
        symbol: 'VOO',
        name: 'Vanguard S&P 500',
        quantity: -1,
        price: 125,
        tradeType: 'close',
        tradeDate: DateTime(2026, 10, 20),
        realizedPL: 25,
        commission: 0.5,
        rawCurrency: 'USD',
      ),
    ];
    var backCalls = 0;
    var addCalls = 0;
    Set<int>? deletedIds;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopTradeHistory(
            onBack: () => backCalls++,
            symbol: 'VOO',
            name: 'Vanguard S&P 500',
            position: null,
            trades: trades,
            totalRealizedUsd: 25,
            realizedToday: null,
            totalGain: 25,
            hasImportedRealized: true,
            brokerManaged: false,
            emptyState: const Text('Empty'),
            onAddTrade: () => addCalls++,
            onEditTrade: (_) async {},
            onDeleteTrade: (_) async {},
            onDeleteTrades: (ids) async => deletedIds = ids,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('desktop-trade-history-content')),
      findsOneWidget,
    );
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('VOO · Trade History'), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    await tester.tap(find.byKey(const Key('embedded-trade-history-back')));
    expect(backCalls, 1);
    expect(find.text('BUY'), findsOneWidget);
    expect(find.text('SELL'), findsOneWidget);

    List<String?> visibleDates() {
      final table = tester.widget<DataTable>(find.byType(DataTable));
      return [
        for (final row in table.rows)
          (row.cells.first.child as DesktopContextMenu).child is Text
              ? ((row.cells.first.child as DesktopContextMenu).child as Text)
                  .data
              : null,
      ];
    }

    expect(visibleDates(), ['20 Oct 2026', '01 Oct 2026']);
    await tester.tap(find.text('Date'));
    await tester.pumpAndSettle();
    expect(visibleDates(), ['01 Oct 2026', '20 Oct 2026']);

    await tester.tap(find.text('Buy'));
    await tester.pumpAndSettle();
    expect(find.text('BUY'), findsOneWidget);
    expect(find.text('SELL'), findsNothing);
    expect(visibleDates(), ['01 Oct 2026']);

    await tester.tap(find.text('Sell'));
    await tester.pumpAndSettle();
    expect(find.text('BUY'), findsNothing);
    expect(find.text('SELL'), findsOneWidget);
    expect(visibleDates(), ['20 Oct 2026']);

    await tester.tap(find.text('Add trade'));
    expect(addCalls, 1);

    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    var table = tester.widget<DataTable>(find.byType(DataTable));
    expect(table.showCheckboxColumn, isTrue);
    table.rows.first.onSelectChanged!(true);
    await tester.pumpAndSettle();
    table = tester.widget<DataTable>(find.byType(DataTable));
    table.rows.last.onSelectChanged!(true);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('desktop-trade-delete-selected')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('desktop-trade-delete-selected')));
    await tester.pumpAndSettle();
    expect(deletedIds, {1, 2});
  });

  testWidgets('trade rows use edit and delete icon buttons and vi target',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final trades = [
      for (var id = 1; id <= 3; id++)
        Trade(
          id: id,
          symbol: 'VOO',
          name: 'Vanguard S&P 500',
          quantity: 1,
          price: 100,
          tradeType: 'open',
          tradeDate: DateTime(2026, 10, id),
          realizedPL: 0,
          commission: 0,
          rawCurrency: 'USD',
        ),
    ];
    final edited = <int>[];
    final deleted = <int>[];
    final deletedMany = <Set<int>>[];
    var backCalls = 0;
    final slot = ViTargetSlot();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopTradeHistory(
            viSlot: slot,
            onBack: () => backCalls++,
            symbol: 'VOO',
            name: 'Vanguard S&P 500',
            position: null,
            trades: trades,
            totalRealizedUsd: 0,
            realizedToday: null,
            totalGain: 0,
            hasImportedRealized: false,
            brokerManaged: false,
            emptyState: const Text('Empty'),
            onAddTrade: () {},
            onEditTrade: (trade) async => edited.add(trade.id),
            onDeleteTrade: (trade) async => deleted.add(trade.id),
            onDeleteTrades: (ids) async => deletedMany.add(ids),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
    await tester.tap(find.byKey(const ValueKey('desktop-trade-edit-2')));
    await tester.tap(find.byKey(const ValueKey('desktop-trade-delete-3')));
    expect(edited, [2]);
    expect(deleted, [3]);

    final target = slot.target!;
    target.moveFocus(1);
    await tester.pump();
    target.moveFocus(1);
    await tester.pump();
    target.deleteFocus!();
    expect(deleted.last, 2);
    target.toggleSelect!();
    await tester.pump();
    target.deleteFocus!();
    expect(deletedMany.single, {2});
    expect(target.back!(), isTrue);
    expect(backCalls, 1);
  });
}
