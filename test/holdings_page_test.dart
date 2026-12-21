import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:market_monk/desktop_context_menu.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/holdings_page.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/settings_page.dart';
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/vi_navigation.dart';
import 'package:market_monk/utils.dart';
import 'package:provider/provider.dart';
import 'sqlite_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('desktop vi delete restores trades from the undo stack',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      ViNavigation.instance.target = null;
    });
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await seedTestTrade(
      symbol: 'AAA',
      name: 'AAA',
      quantity: 2,
      price: 10,
      tradeType: 'BUY',
      tradeDate: DateTime(2026, 11, 1),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            positionsLoader: (_) async => [
              Position(
                symbol: 'AAA',
                name: 'AAA',
                nativeCurrency: 'USD',
                netShares: 2,
                avgCost: 10,
                currentPrice: 12,
                firstBuyDate: DateTime(2026, 11, 1),
                lastBuyDate: DateTime(2026, 11, 1),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final target = ViNavigation.instance.target!;
    target.moveFocus(1);
    await tester.pumpAndSettle();
    target.deleteFocus?.call();
    await tester.pumpAndSettle();
    expect(find.text('Delete 1 holding?'), findsOneWidget);
    expect(find.textContaining('Undo shortcut'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    final profileId = await profileDataRepository.profileIdForName('Default');
    expect(await profileDataRepository.readTrades(profileId), isEmpty);

    target.undoDelete?.call();
    await tester.pumpAndSettle();
    final restored = await profileDataRepository.readTrades(profileId);
    expect(restored, hasLength(1));
    expect(restored.single.symbol, 'AAA');
    expect(restored.single.quantity, 2);
  });

  testWidgets('mobile selection swaps toolbar actions and confirms deletion',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await seedTestTrade(
      symbol: 'AAA',
      name: 'AAA',
      quantity: 2,
      price: 10,
      tradeType: 'BUY',
      tradeDate: DateTime(2026, 11, 1),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            positionsLoader: (trades) async => trades.isEmpty
                ? []
                : [
                    Position(
                      symbol: 'AAA',
                      name: 'AAA',
                      nativeCurrency: 'USD',
                      netShares: 2,
                      avgCost: 10,
                      currentPrice: 12,
                      firstBuyDate: DateTime(2026, 11, 1),
                      lastBuyDate: DateTime(2026, 11, 1),
                    ),
                  ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> selectAll() async {
      await tester.tap(find.byKey(const Key('holdings-menu-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
    }

    await selectAll();
    expect(find.byKey(const Key('holdings-settings-button')), findsNothing);
    expect(find.byKey(const Key('holdings-delete-button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('holdings-menu-button')));
    await tester.pumpAndSettle();
    expect(find.text('Copy selected'), findsOneWidget);
    await tester.tap(find.text('Cancel selection'));
    await tester.pumpAndSettle();
    await selectAll();
    await tester.tap(find.byKey(const Key('holdings-clear-selection-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('holdings-settings-button')), findsOneWidget);
    expect(find.byKey(const Key('holdings-delete-button')), findsNothing);

    await selectAll();
    await tester.tap(find.byKey(const Key('holdings-delete-button')));
    await tester.pumpAndSettle();
    expect(find.text('Delete 1 holding?'), findsOneWidget);
    final profileId = await profileDataRepository.profileIdForName('Default');
    expect(await profileDataRepository.readTrades(profileId), hasLength(1));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('holdings-delete-button')), findsOneWidget);
    expect(await profileDataRepository.readTrades(profileId), hasLength(1));
    await tester.tap(find.byKey(const Key('holdings-delete-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(await profileDataRepository.readTrades(profileId), isEmpty);
    expect(find.byKey(const Key('holdings-settings-button')), findsOneWidget);
  });

  testWidgets('cash-only IBKR account appears in mobile holdings',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'secret-token',
      ),
    );
    await accounts.cachePortfolio(
      'Default',
      [],
      const IbkrAccountValue(value: 100, currency: 'USD'),
      netLiquidationUsd: 100,
      cashBalance: const IbkrAccountValue(value: 100, currency: 'USD'),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            ibkrTradeHistoryLoader: (_) async =>
                const IbkrTradeHistory(available: false, trades: []),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('holdings-ibkr-cash')), findsOneWidget);
    expect(find.text('100.0% allocation'), findsOneWidget);
    expect(find.text('No IBKR stocks found'), findsNothing);
  });

  testWidgets('desktop IBKR holdings show cash separately from stocks',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'secret-token',
      ),
    );
    await accounts.cachePortfolio(
      'Default',
      [
        Position(
          symbol: 'AAPL',
          name: 'Apple',
          nativeCurrency: 'USD',
          netShares: 1,
          avgCost: 65,
          currentPrice: 75,
          firstBuyDate: DateTime(2025),
          lastBuyDate: DateTime(2026),
        ),
      ],
      const IbkrAccountValue(value: 100, currency: 'USD'),
      netLiquidationUsd: 100,
      cashBalance: const IbkrAccountValue(value: 25, currency: 'USD'),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            ibkrTradeHistoryLoader: (_) async =>
                const IbkrTradeHistory(available: false, trades: []),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('25.0% allocation'), findsOneWidget);
    final table = tester.widget<DataTable>(find.byType(DataTable));
    expect(table.rows, hasLength(2));
    expect(table.rows.first.onSelectChanged, isNull);
    expect(find.text('Cash · 25.0%'), findsOneWidget);
  });

  testWidgets(
    'mobile long press and search-menu select all retain hidden picks',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await seedTestSqlite({});
      final accounts = testAccountManager();
      await accounts.init();
      Position position(String symbol) => Position(
            symbol: symbol,
            name: symbol,
            nativeCurrency: 'USD',
            netShares: 1,
            avgCost: 10,
            currentPrice: 12,
            firstBuyDate: DateTime(2025),
            lastBuyDate: DateTime(2026),
          );
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsState()),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: MaterialApp(
            home: HoldingsPage(
              positionsLoader: (_) async => [
                position('AAA'),
                position('BBB'),
                position('CCC'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      ListTile tile(String symbol) => tester.widget<ListTile>(
            find.ancestor(
              of: find.text(symbol),
              matching: find.byType(ListTile),
            ),
          );

      await tester.tap(find.byKey(const Key('holdings-menu-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      expect(tile('AAA').selected, isTrue);
      expect(tile('CCC').selected, isTrue);
      await tester.tap(find.byKey(const Key('holdings-menu-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deselect all'));
      await tester.pumpAndSettle();
      expect(tile('AAA').selected, isFalse);

      final idleLeading = tile('AAA').leading! as SizedBox;
      expect(idleLeading.width, 40);
      expect(idleLeading.height, 40);
      await tester.longPress(find.text('AAA'));
      await tester.pumpAndSettle();
      expect(tile('AAA').selected, isTrue);
      final selectedLeading = tile('AAA').leading! as SizedBox;
      expect(selectedLeading.width, idleLeading.width);
      expect(selectedLeading.height, idleLeading.height);
      expect(tile('BBB').selected, isFalse);

      await tester.tap(find.text('BBB'));
      await tester.pumpAndSettle();
      expect(tile('BBB').selected, isTrue);

      await tester.tap(find.byKey(const Key('holdings-menu-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      expect(tile('CCC').selected, isTrue);

      await tester.enterText(find.byType(EditableText).first, 'AAA');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('holdings-menu-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deselect all'));
      await tester.pumpAndSettle();
      expect(tile('AAA').selected, isFalse);

      await tester.enterText(find.byType(EditableText).first, '');
      await tester.pumpAndSettle();
      expect(tile('BBB').selected, isTrue);
      expect(tile('CCC').selected, isTrue);
    },
  );

  testWidgets('desktop holdings show permanent selectable checkbox column', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    Position position(String symbol) => Position(
          symbol: symbol,
          name: symbol,
          nativeCurrency: 'USD',
          netShares: 1,
          avgCost: 10,
          currentPrice: 12,
          firstBuyDate: DateTime(2025),
          lastBuyDate: DateTime(2026),
        );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            positionsLoader: (_) async => [
              position('AAA'),
              position('BBB'),
              position('CCC'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    DataTable table() => tester.widget<DataTable>(find.byType(DataTable));
    expect(table().showCheckboxColumn, isTrue);
    expect(table().rows.every((row) => row.onSelectChanged != null), isTrue);
    expect(table().rows.every((row) => !row.selected), isTrue);

    table().rows.first.onSelectChanged!(true);
    await tester.pumpAndSettle();
    expect(table().rows.first.selected, isTrue);
    expect(find.text('Delete (1)'), findsOneWidget);

    table().onSelectAll!(true);
    await tester.pumpAndSettle();
    expect(table().rows.every((row) => row.selected), isTrue);

    table().onSelectAll!(false);
    await tester.pumpAndSettle();
    expect(table().rows.every((row) => !row.selected), isTrue);
    expect(table().showCheckboxColumn, isTrue);
  });

  testWidgets('switching back to a profile reuses its holdings immediately', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Second');

    Position position(String symbol) => Position(
          symbol: symbol,
          name: symbol,
          nativeCurrency: 'USD',
          netShares: 1,
          avgCost: 100,
          currentPrice: 110,
          firstBuyDate: DateTime(2025),
          lastBuyDate: DateTime(2026),
        );
    final delayedDefault = Completer<List<Position>>();
    var delayDefault = false;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            positionsLoader: (_) {
              if (accounts.activeAccount == 'Second') {
                return Future.value([position('SECOND')]);
              }
              return delayDefault
                  ? delayedDefault.future
                  : Future.value([position('DEFAULT')]);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('DEFAULT'), findsWidgets);

    await accounts.switchAccount('Second');
    await tester.pumpAndSettle();
    expect(find.text('SECOND'), findsWidgets);
    expect(find.text('DEFAULT'), findsNothing);

    delayDefault = true;
    await accounts.switchAccount('Default');
    await tester.pump();
    expect(find.text('Default · Holdings'), findsOneWidget);
    expect(find.text('DEFAULT'), findsWidgets);
    expect(find.text('SECOND'), findsNothing);

    delayedDefault.complete([position('DEFAULT')]);
    await tester.pumpAndSettle();
    expect(find.text('DEFAULT'), findsWidgets);
  });

  testWidgets('first visit shows cached local holdings before prices load',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Cached');
    final position = Position(
      symbol: 'CACHED',
      name: 'Cached position',
      nativeCurrency: 'USD',
      netShares: 2,
      avgCost: 100,
      currentPrice: 110,
      firstBuyDate: DateTime(2025),
      lastBuyDate: DateTime(2026),
    );
    await accounts.cachePortfolio('Cached', [position], null);
    final delayed = Completer<List<Position>>();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(positionsLoader: (_) => delayed.future),
        ),
      ),
    );
    await accounts.switchAccount('Cached');
    await tester.pump();
    expect(find.text('Cached · Holdings'), findsOneWidget);
    expect(find.text('CACHED'), findsWidgets);
    delayed.complete([position]);
    await tester.pumpAndSettle();
  });

  testWidgets('local holdings navigation does not show a spinner',
      (tester) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(positionsLoader: (_) async => []),
        ),
      ),
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  for (final width in [400.0, 1400.0]) {
    testWidgets('holdings updates privacy after settings at width $width',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        maskCurrencyAmounts = false;
      });
      await seedTestSqlite({});
      allRatesFromUsd
        ..clear()
        ..['USD'] = 1;
      final accounts = testAccountManager();
      await accounts.init();
      final settings = SettingsState();
      addTearDown(settings.dispose);
      await settings.initialized;
      await settings.setHideDollarAmounts(true);
      final position = Position(
        symbol: 'VOO',
        name: 'Vanguard S&P 500',
        nativeCurrency: 'USD',
        netShares: 10,
        avgCost: 500,
        currentPrice: 550,
        firstBuyDate: DateTime(2025),
        lastBuyDate: DateTime(2026),
      );
      var positionLoads = 0;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: MaterialApp(
            home: HoldingsPage(
              positionsLoader: (_) async {
                positionLoads++;
                return [position];
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(r'$5,500.00'), findsNothing);
      expect(find.text('••••'), findsWidgets);
      final initialLoads = positionLoads;

      for (final hidden in [false, true]) {
        if (width < 1000) {
          await tester.tap(find.byKey(const Key('holdings-settings-button')));
        } else {
          Navigator.of(tester.element(find.byType(HoldingsPage))).push(
            MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
          );
        }
        await tester.pumpAndSettle();
        final privacyTile =
            find.widgetWithText(ListTile, 'Hide dollar amounts');
        await tester.ensureVisible(privacyTile);
        await tester.tap(privacyTile);
        await tester.pumpAndSettle();
        expect(settings.hideDollarAmounts, hidden);
        Navigator.of(tester.element(find.byType(SettingsPage))).pop();
        await tester.pumpAndSettle();
        expect(find.text(r'$5,500.00'), hidden ? findsNothing : findsWidgets);
        expect(find.text('••••'), hidden ? findsWidgets : findsNothing);
        expect(positionLoads, initialLoads);
      }
    });
  }

  testWidgets('desktop open positions summary colors gains and losses',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    Position position(String symbol, double price) => Position(
          symbol: symbol,
          name: symbol,
          nativeCurrency: 'USD',
          netShares: 1,
          avgCost: 100,
          currentPrice: price,
          firstBuyDate: DateTime(2025),
          lastBuyDate: DateTime(2026),
        );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.linux),
          home: HoldingsPage(
            positionsLoader: (_) async => [
              position('GAIN', 110),
              position('LOSS', 90),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final breakdown = tester.widget<Text>(
      find.byKey(const Key('desktop-holdings-position-breakdown')),
    );
    final spans = (breakdown.textSpan as TextSpan).children!;
    expect(spans[0].toPlainText(), '1 positive');
    expect((spans[0] as TextSpan).style?.color, const Color(0xFF247333));
    expect(spans[1].toPlainText(), ' · ');
    expect(spans[2].toPlainText(), '1 negative');
    expect((spans[2] as TextSpan).style?.color, const Color(0xFFB3261E));
  });

  testWidgets('desktop holdings renders sortable data table', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();
    final position = Position(
      symbol: 'VOO',
      name: 'VANGUARD S&P 500 ETF',
      nativeCurrency: 'USD',
      netShares: 10,
      avgCost: 500,
      currentPrice: 550,
      firstBuyDate: DateTime(2025),
      lastBuyDate: DateTime(2026),
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          theme: ThemeData(platform: TargetPlatform.linux),
          home: HoldingsPage(
            positionsLoader: (_) async => [position],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('Default · Holdings'), findsOneWidget);
    expect(find.text('VOO'), findsOneWidget);
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.down(tester.getCenter(find.text('VOO')));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.text('Trade History'), findsOneWidget);
    expect(find.text('Open chart'), findsOneWidget);
    expect(find.text('Add favorite'), findsOneWidget);
    expect(find.text('Add trade'), findsWidgets);
    expect(find.text('Delete'), findsOneWidget);
    expect(find.text('Copy symbol'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete 1 holding?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('VOO'), findsOneWidget);

    expect(find.text('VANGUARD S&P 500 ETF'), findsOneWidget);
    expect(find.text('Market value'), findsNWidgets(2));
    expect(find.text('Cost basis'), findsOneWidget);
    expect(find.text('Unrealized P/L'), findsOneWidget);
    expect(find.text('Shares'), findsOneWidget);
    expect(find.text('Avg cost'), findsOneWidget);
    expect(find.text('Price'), findsOneWidget);
    expect(find.text('Return'), findsOneWidget);
    expect(find.byType(ListTile), findsNothing);
    expect(find.byTooltip('Refresh'), findsOneWidget);
    final desktopPadding = tester.widget<Padding>(
      find.byKey(const Key('desktop-holdings-content')),
    );
    expect(desktopPadding.padding, EdgeInsets.zero);
    final scrollbars = tester.widgetList<Scrollbar>(
      find.descendant(
        of: find.byKey(const Key('desktop-holdings-content')),
        matching: find.byType(Scrollbar),
      ),
    );
    expect(
      scrollbars.any((scrollbar) => scrollbar.controller?.hasClients ?? false),
      true,
    );

    await tester.tap(find.text('Return'));
    await tester.pump();

    expect(tester.takeException(), null);
  });

  testWidgets('desktop holdings can sort every column in both directions',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    allRatesFromUsd
      ..clear()
      ..['USD'] = 1;
    final accounts = testAccountManager();
    await accounts.init();
    final positions = [
      Position(
        symbol: 'AAA',
        name: 'Alpha',
        nativeCurrency: 'USD',
        netShares: 5,
        avgCost: 20,
        currentPrice: 15,
        firstBuyDate: DateTime(2025),
        lastBuyDate: DateTime(2026),
      ),
      Position(
        symbol: 'ZZZ',
        name: 'Zulu',
        nativeCurrency: 'USD',
        netShares: 2,
        avgCost: 50,
        currentPrice: 100,
        firstBuyDate: DateTime(2025),
        lastBuyDate: DateTime(2026),
      ),
    ];
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(positionsLoader: (_) async => positions),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final (columnIndex, descendingFirst) in [
      (0, 'AAA'),
      (1, 'AAA'),
      (2, 'ZZZ'),
      (3, 'ZZZ'),
      (4, 'ZZZ'),
      (5, 'ZZZ'),
      (6, 'ZZZ'),
    ]) {
      var table = tester.widget<DataTable>(find.byType(DataTable));
      expect(table.columns[columnIndex].onSort, isNotNull);
      table.columns[columnIndex].onSort!(columnIndex, false);
      await tester.pump();
      table = tester.widget<DataTable>(find.byType(DataTable));
      expect(table.sortColumnIndex, columnIndex);
      final firstDy = tester.getTopLeft(find.text(descendingFirst)).dy;
      final secondDy = tester
          .getTopLeft(
            find.text(descendingFirst == 'AAA' ? 'ZZZ' : 'AAA'),
          )
          .dy;
      expect(firstDy, lessThan(secondDy));

      table.columns[columnIndex].onSort!(columnIndex, true);
      await tester.pump();
      table = tester.widget<DataTable>(find.byType(DataTable));
      expect(table.sortAscending, isNot(columnIndex == 0));
      expect(
        tester.getTopLeft(find.text(descendingFirst)).dy,
        greaterThan(
          tester
              .getTopLeft(
                find.text(descendingFirst == 'AAA' ? 'ZZZ' : 'AAA'),
              )
              .dy,
        ),
      );
    }
  });

  for (final width in [879.0, 960.0, 1400.0, 1920.0, 2560.0]) {
    testWidgets('desktop holdings at ${width}px sizes holding to its content',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await seedTestSqlite({});

      final accounts = testAccountManager();
      await accounts.init();
      final position = Position(
        symbol: 'VOO',
        name: 'VANGUARD S&P 500 ETF',
        nativeCurrency: 'USD',
        netShares: 10,
        avgCost: 500,
        currentPrice: 550,
        firstBuyDate: DateTime(2025),
        lastBuyDate: DateTime(2026),
      );

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsState()),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: MaterialApp(
            home: HoldingsPage(
              positionsLoader: (_) async => [position],
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(DataTable), findsOneWidget);
      for (final header in [
        'Holding',
        'Shares',
        'Avg cost',
        'Price',
        'Market value',
        'P/L',
        'Return',
      ]) {
        expect(find.text(header), findsWidgets);
      }
      expect(find.byKey(const Key('desktop-holdings-metrics')), findsOneWidget);
      expect(find.byKey(const Key('desktop-holdings-refresh')), findsOneWidget);
      expect(
        find.ancestor(
          of: find.byKey(const Key('desktop-holdings-refresh')),
          matching: find.byType(TextField),
        ),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(find.text('Shares')).dx -
            tester.getTopLeft(find.text('Holding')).dx,
        lessThan(350),
      );
      expect(
        tester
            .widget<DataTable>(find.byType(DataTable))
            .columns
            .first
            .columnWidth,
        isA<IntrinsicColumnWidth>(),
      );
      final gapAfterHolding = tester.getTopLeft(find.text('Shares')).dx -
          tester.getTopRight(find.text('VANGUARD S&P 500 ETF')).dx;
      expect(gapAfterHolding, inInclusiveRange(0, 60));
      final marketValueMetric = find.descendant(
        of: find.byKey(const Key('desktop-holdings-metrics')),
        matching: find.text('Market value'),
      );
      expect(
        tester.getTopLeft(marketValueMetric).dy,
        tester.getTopLeft(find.text('Cost basis')).dy,
      );
      final positionsDy = tester.getTopLeft(find.text('Open positions')).dy;
      final marketValueDy = tester.getTopLeft(marketValueMetric).dy;
      if (width < 1100) {
        expect(positionsDy, greaterThan(marketValueDy));
      } else {
        expect((positionsDy - marketValueDy).abs(), lessThan(24));
      }

      final horizontalScrollbar = tester.widget<Scrollbar>(
        find.byKey(const Key('desktop-holdings-horizontal-scrollbar')),
      );
      expect(horizontalScrollbar.thumbVisibility, true);
      final horizontalScroll = tester.widget<SingleChildScrollView>(
        find.byKey(const Key('desktop-holdings-horizontal-scroll')),
      );
      expect(horizontalScroll.scrollDirection, Axis.horizontal);
      expect(horizontalScroll.controller?.hasClients, true);
      final controller = horizontalScroll.controller!;
      if (width < 1100) {
        expect(controller.position.maxScrollExtent, greaterThan(0));
        expect(
          tester.getSize(find.byType(DataTable)).width,
          greaterThan(width),
        );
        final initialOffset = controller.offset;
        await tester.drag(
          find.byKey(const Key('desktop-holdings-horizontal-scroll')),
          const Offset(-360, 0),
        );
        await tester.pumpAndSettle();
        expect(controller.offset, greaterThan(initialOffset));
        controller.jumpTo(controller.position.maxScrollExtent);
        await tester.pumpAndSettle();
      } else {
        expect(controller.position.maxScrollExtent, 0);
        final tableWidth = tester.getSize(find.byType(DataTable)).width;
        final viewportWidth = tester
            .getSize(
              find.byKey(const Key('desktop-holdings-horizontal-scroll')),
            )
            .width;
        expect(tableWidth, greaterThanOrEqualTo(viewportWidth - 16));
        expect(tableWidth, lessThan(width));
      }
      expect(tester.takeException(), null);
      expect(tester.getCenter(find.text('Return')).dx, lessThan(width));
      await tester.tap(find.text('Return'));
      await tester.pump();
      expect(tester.takeException(), null);
    });
  }

  testWidgets('desktop holdings matches portfolio cash-out P/L',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    allRatesFromUsd
      ..clear()
      ..['USD'] = 1;

    final accounts = testAccountManager();
    await accounts.init();
    final position = Position(
      symbol: 'VOO',
      name: 'VANGUARD S&P 500 ETF',
      nativeCurrency: 'USD',
      netShares: 10,
      avgCost: 500,
      currentPrice: 550,
      firstBuyDate: DateTime(2025),
      lastBuyDate: DateTime(2026),
    );
    await accounts.cachePortfolio(
      'Default',
      [position],
      const IbkrAccountValue(value: 24278.20, currency: 'USD'),
    );
    await accounts.cacheIbkrPerformance(
      'Default',
      IbkrPerformanceSeries(
        period: '1Y',
        measure: 'TWR',
        currency: 'USD',
        startDate: DateTime(2026, 1, 1),
        startNav: 0,
        dates: [
          DateTime(2026, 1, 2),
          DateTime(2026, 1, 3),
          DateTime(2026, 1, 4),
        ],
        nav: const [3355.69, 3355.196063, 23326.951487],
        cashFlows: const [0, 0, 0],
        returnDates: [
          DateTime(2026, 1, 2),
          DateTime(2026, 1, 3),
          DateTime(2026, 1, 4),
        ],
        returns: const [0, -0.00014719, -0.00063536],
      ),
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(positionsLoader: (_) async => [position]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(r'+$939.36'), findsOneWidget);
    expect(find.text(r'+$500.00'), findsOneWidget);
  });

  testWidgets('desktop holdings profile picker switches accounts',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({
      'accounts': ['Default', 'Brokerage'],
    });

    final accounts = testAccountManager();
    await accounts.init();
    final position = Position(
      symbol: 'VOO',
      name: 'VANGUARD S&P 500 ETF',
      nativeCurrency: 'USD',
      netShares: 10,
      avgCost: 500,
      currentPrice: 550,
      firstBuyDate: DateTime(2025),
      lastBuyDate: DateTime(2026),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(positionsLoader: (_) async => [position]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('holdings-menu-button')),
      findsNothing,
    );

    await tester.tap(find.byKey(const Key('holdings-profile-picker')));
    await tester.pumpAndSettle();

    expect(accounts.activeAccount, 'Default');
    expect(find.text('Brokerage'), findsOneWidget);
    expect(find.byType(CheckedPopupMenuItem<String>), findsNWidgets(2));

    await tester.tap(
      find.widgetWithText(CheckedPopupMenuItem<String>, 'Brokerage'),
    );
    await tester.pumpAndSettle();
    expect(accounts.activeAccount, 'Brokerage');
    expect(find.text('Brokerage · Holdings'), findsOneWidget);
  });

  testWidgets('realized profits appear in holding details, not the mobile list',
      (tester) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'test-token',
      ),
    );
    await accounts.cachePortfolio(
      'Default',
      [
        Position(
          symbol: 'VOO',
          name: 'Vanguard S&P 500',
          nativeCurrency: 'USD',
          netShares: 10,
          avgCost: 500,
          currentPrice: 550,
          firstBuyDate: DateTime(2025),
          lastBuyDate: DateTime(2026),
        ),
      ],
      const IbkrAccountValue(value: 5500, currency: 'USD'),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            ibkrTradeHistoryLoader: (_) async => IbkrTradeHistory(
              available: true,
              trades: [
                IbkrTrade(
                  symbol: 'VOO',
                  name: 'Vanguard S&P 500',
                  currency: 'USD',
                  conid: 42,
                  quantity: -1,
                  price: 550,
                  tradeType: 'SELL',
                  tradeDate: DateTime.now(),
                  realizedPnl: 42,
                  commission: 0,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('VOO'), findsOneWidget);
    expect(find.textContaining('Realized'), findsNothing);

    await tester.tap(find.text('VOO'));
    await tester.pumpAndSettle();
    expect(find.text('Realized P/L today'), findsOneWidget);
    expect(find.text('Imported realized P/L'), findsOneWidget);
  });

  testWidgets('desktop closed holdings do not show realized P/L in the table',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'test-token',
      ),
    );
    await accounts.cachePortfolio('Default', [], null);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            ibkrTradeHistoryLoader: (_) async => IbkrTradeHistory(
              available: true,
              trades: [
                IbkrTrade(
                  symbol: 'VOO',
                  name: 'Vanguard S&P 500',
                  currency: 'USD',
                  conid: 42,
                  quantity: -1,
                  price: 550,
                  tradeType: 'SELL',
                  tradeDate: DateTime.now(),
                  realizedPnl: 123,
                  commission: 0,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final table = tester.widget<DataTable>(find.byType(DataTable));
    expect(table.rows, hasLength(1));
    expect(find.text('VOO'), findsOneWidget);
    final menu = table.rows.single.cells[5].child as DesktopContextMenu;
    final pnlCell = menu.child as Align;
    expect((pnlCell.child! as Text).data, '—');
    expect(find.textContaining('Realized'), findsNothing);
  });

  testWidgets('cached IBKR cash appears in mobile holdings', (tester) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'test-token',
      ),
    );
    await accounts.cachePortfolio(
      'Default',
      const [],
      const IbkrAccountValue(value: 17, currency: 'NZD'),
      cashBalance: const IbkrAccountValue(value: 17, currency: 'NZD'),
      cashUsd: 10,
    );
    final pending = Completer<IbkrPortfolioSnapshot>();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            ibkrLoader: (_) => pending.future,
            ibkrTradeHistoryLoader: (_) async =>
                const IbkrTradeHistory(available: false, trades: []),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('holdings-ibkr-cash')), findsOneWidget);
    expect(find.text('Cash'), findsOneWidget);
  });

  testWidgets('cached IBKR positions show before trade history completes',
      (tester) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'test-token',
      ),
    );
    final position = Position(
      symbol: 'VOO',
      name: 'VANGUARD S&P 500 ETF',
      nativeCurrency: 'USD',
      netShares: 10,
      avgCost: 500,
      currentPrice: 550,
      firstBuyDate: DateTime(2025),
      lastBuyDate: DateTime(2026),
    );
    await accounts.cachePortfolio(
      'Default',
      [position],
      const IbkrAccountValue(value: 5500, currency: 'USD'),
    );

    final pendingTrades = Completer<IbkrTradeHistory>();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            ibkrTradeHistoryLoader: (_) => pendingTrades.future,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('VOO'), findsOneWidget);
    expect(find.text('No IBKR stocks found'), findsNothing);

    pendingTrades.complete(
      const IbkrTradeHistory(available: false, trades: []),
    );
    await tester.pumpAndSettle();
    expect(find.text('VOO'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'other');
    await tester.pump();
    expect(find.text('No IBKR stocks found'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'VOO');
    await tester.pump();
    expect(find.text('VOO'), findsNWidgets(2));
  });

  testWidgets('IBKR portfolio loads without local trade records',
      (tester) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'test-token',
      ),
    );
    final pendingPortfolio = Completer<IbkrPortfolioSnapshot>();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            ibkrLoader: (_) => pendingPortfolio.future,
            ibkrTradeHistoryLoader: (_) async =>
                const IbkrTradeHistory(available: false, trades: []),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('No IBKR stocks found'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    pendingPortfolio.complete(
      const IbkrPortfolioSnapshot(
        account: 'U1234',
        positions: [
          IbkrPosition(
            symbol: 'NVDA',
            securityType: 'STK',
            currency: 'USD',
            exchange: 'NASDAQ',
            conid: 1234,
            quantity: 5,
            marketPrice: 100,
            marketValue: 500,
            averageCost: 90,
            unrealizedPnl: 50,
            realizedPnl: 0,
          ),
        ],
        summary: {},
        ledger: {},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('NVDA'), findsOneWidget);
    expect(find.text('No IBKR stocks found'), findsNothing);
  });

  testWidgets('switching IBKR accounts starts a separate holdings load',
      (tester) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('IBKR Bot');
    for (final account in ['Default', 'IBKR Bot']) {
      await accounts.setIbkrConfig(
        account,
        IbkrAccountConfig(
          enabled: true,
          baseUrl: 'https://$account.example.test',
          token: 'test-token',
        ),
      );
      await accounts.cachePortfolio(
        account,
        [
          Position(
            symbol: account == 'Default' ? 'VOO' : 'NVDA',
            name: account == 'Default' ? 'Vanguard' : 'Nvidia',
            nativeCurrency: 'USD',
            netShares: 1,
            avgCost: 100,
            currentPrice: 110,
            firstBuyDate: DateTime(2025),
            lastBuyDate: DateTime(2026),
          ),
        ],
        const IbkrAccountValue(value: 110, currency: 'USD'),
      );
    }

    final firstAccountTrades = Completer<IbkrTradeHistory>();
    var secondAccountLoads = 0;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            ibkrTradeHistoryLoader: (config) {
              if (config.baseUrl.contains('Default')) {
                return firstAccountTrades.future;
              }
              secondAccountLoads++;
              return Future.value(
                const IbkrTradeHistory(available: true, trades: []),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('VOO'), findsOneWidget);

    await accounts.switchAccount('IBKR Bot');
    await tester.pumpAndSettle();
    expect(secondAccountLoads, 1);
    expect(find.text('NVDA'), findsOneWidget);
    expect(find.text('VOO'), findsNothing);

    firstAccountTrades.complete(
      const IbkrTradeHistory(available: false, trades: []),
    );
    await tester.pumpAndSettle();
    expect(find.text('NVDA'), findsOneWidget);
    expect(find.text('VOO'), findsNothing);
  });

  testWidgets('IBKR holdings stay visible when a refresh fails',
      (tester) async {
    await seedTestSqlite({});

    final accounts = testAccountManager();
    await accounts.init();
    await accounts.setIbkrConfig(
      'Default',
      const IbkrAccountConfig(
        enabled: true,
        baseUrl: 'https://ibkr.example.test',
        token: 'secret-token',
      ),
    );
    final position = Position(
      symbol: 'VOO',
      name: 'VANGUARD S&P 500 ETF',
      nativeCurrency: 'USD',
      netShares: 10,
      avgCost: 500,
      currentPrice: 550,
      firstBuyDate: DateTime(2025),
      lastBuyDate: DateTime(2026),
    );
    await accounts.cachePortfolio(
      'Default',
      [position],
      const IbkrAccountValue(value: 5500, currency: 'USD'),
      netLiquidationUsd: 5500,
    );

    var portfolioLoads = 0;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: MaterialApp(
          home: HoldingsPage(
            ibkrLoader: (_) async {
              portfolioLoads++;
              throw StateError('backend offline');
            },
            ibkrTradeHistoryLoader: (_) async =>
                const IbkrTradeHistory(available: false, trades: []),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('VOO'), findsOneWidget);

    accounts.requestIbkrRefresh();
    await tester.pumpAndSettle();

    expect(portfolioLoads, 1);
    expect(find.text('VOO'), findsOneWidget);
  });
}
