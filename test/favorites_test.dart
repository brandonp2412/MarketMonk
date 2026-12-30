import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/charts/chart_widgets.dart';
import 'package:market_monk/main.dart';
import 'package:market_monk/market_line_chart.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/vi_hotkeys.dart';
import 'package:market_monk/utils.dart';
import 'package:provider/provider.dart';
import 'sqlite_test_support.dart';

Future<void> _pumpApp(
  WidgetTester tester,
  AccountManager accounts, {
  SettingsState? settings,
}) async {
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        if (settings == null)
          ChangeNotifierProvider(create: (_) => SettingsState())
        else
          ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: accounts),
      ],
      child: const MyApp(),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('mobile favorites sit in the empty search bar', (tester) async {
    await seedTestSqlite({
      'favoriteStocks': ['AAPL', 'MSFT'],
    });
    cacheSymbolMeta('AAPL', 'USD');
    cacheSymbolMeta('MSFT', 'USD');

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await _pumpApp(tester, testAccountManager());

    final bar = tester.getRect(find.byType(SearchBar));
    final favorite = tester.getRect(find.byType(FavoriteChartCard).first);
    expect(bar.contains(favorite.center), isTrue);
    expect(find.text('Search stocks...'), findsNothing);
    expect(
      tester
          .widget<FavoriteChartCard>(find.byType(FavoriteChartCard).first)
          .compact,
      isTrue,
    );

    // Tapping the bar away from a favorite starts a search.
    await tester.tapAt(Offset(bar.right - 110, bar.center.dy));
    await tester.pumpAndSettle();
    expect(find.byType(FavoriteChartCard), findsNothing);
    expect(find.text('Search stocks...'), findsOneWidget);
  });

  testWidgets('desktop vi navigation focuses favorites then portfolios', (
    tester,
  ) async {
    await seedTestSqlite({
      'favoriteStocks': ['AAPL', 'MSFT'],
    });
    cacheSymbolMeta('AAPL', 'USD');
    cacheSymbolMeta('MSFT', 'USD');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final settings = SettingsState();
    await settings.initialized;
    await settings.setViModeEnabled(true);
    installDesktopViHotkeys(settings);
    await _pumpApp(tester, testAccountManager(), settings: settings);

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(key);
      await tester.sendKeyUpEvent(key);
      await tester.pump();
    }

    expect(
      tester
          .widget<Semantics>(find.byKey(const Key('chart-favorite-AAPL')))
          .properties
          .focused,
      isFalse,
    );
    await press(LogicalKeyboardKey.keyJ);
    expect(
      tester
          .widget<Semantics>(find.byKey(const Key('chart-favorite-AAPL')))
          .properties
          .focused,
      isTrue,
    );
    await press(LogicalKeyboardKey.keyJ);
    expect(
      tester
          .widget<Semantics>(find.byKey(const Key('chart-favorite-MSFT')))
          .properties
          .focused,
      isTrue,
    );
    await press(LogicalKeyboardKey.keyJ);
    expect(
      tester
          .widget<ListTile>(
            find.byKey(const Key('chart-account-selector-Default')),
          )
          .selected,
      isTrue,
    );
    await press(LogicalKeyboardKey.keyK);
    expect(
      tester
          .widget<Semantics>(find.byKey(const Key('chart-favorite-MSFT')))
          .properties
          .focused,
      isTrue,
    );
    await press(LogicalKeyboardKey.keyK);
    expect(
      tester
          .widget<Semantics>(find.byKey(const Key('chart-favorite-AAPL')))
          .properties
          .focused,
      isTrue,
    );
    await press(LogicalKeyboardKey.keyJ);
    await press(LogicalKeyboardKey.keyJ);
    await press(LogicalKeyboardKey.space);
    expect(
      tester
          .widget<FavoriteChartCard>(find.byType(FavoriteChartCard).first)
          .selected,
      isFalse,
    );
    expect(
      tester
          .widget<FavoriteChartCard>(find.byType(FavoriteChartCard).last)
          .selected,
      isFalse,
    );
  });
  testWidgets('long press confirms favorite removal in a bottom sheet', (
    tester,
  ) async {
    await seedTestSqlite({
      'favoriteStocks': ['AAPL'],
    });
    cacheSymbolMeta('AAPL', 'USD');
    await seedTestCandle('AAPL', DateTime.now(), 190);
    await _pumpApp(tester, testAccountManager());
    final prefs = await SqliteSettings.getInstance();

    await tester.longPress(find.text('AAPL'));
    await tester.pumpAndSettle();
    final sheet = find.byType(BottomSheet);
    expect(
      find.descendant(of: sheet, matching: find.text('AAPL')),
      findsNothing,
    );
    expect(
      find.descendant(of: sheet, matching: find.byIcon(Icons.close)),
      findsOneWidget,
    );
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    final nameField = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(nameField, 'Apple');
    await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
    await tester.pumpAndSettle();
    expect(find.text('Apple'), findsOneWidget);
    expect(prefs.getString('favoriteName:AAPL'), 'Apple');
    expect(prefs.getStringList('favoriteStocks'), ['AAPL']);

    await tester.longPress(find.text('Apple'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(nameField).controller!.text, 'Apple');
    await tester.enterText(nameField, '');
    await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
    await tester.pumpAndSettle();
    expect(find.text('AAPL'), findsOneWidget);
    expect(prefs.getString('favoriteName:AAPL'), isNull);

    await tester.longPress(find.text('AAPL'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(prefs.getStringList('favoriteStocks'), ['AAPL']);
    expect(
      tester.widget<FavoriteChartCard>(find.byType(FavoriteChartCard)).selected,
      isFalse,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('AAPL'), findsOneWidget);
    expect(prefs.getStringList('favoriteStocks'), ['AAPL']);

    await tester.tap(find.text('AAPL'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FavoriteChartCard>(find.byType(FavoriteChartCard)).selected,
      isTrue,
    );
    await tester.longPress(find.text('AAPL'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove favorite'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('AAPL'), findsNothing);
    expect(find.byType(MarketLineChart), findsNothing);
    expect(prefs.getStringList('favoriteStocks'), isEmpty);
  });

  testWidgets(
    'favorites toggle graph lines and selection without opening search',
    (WidgetTester tester) async {
      await seedTestSqlite({
        'favoriteStocks': ['AAPL'],
      });
      // Pre-seed the currency cache so syncCandles doesn't fire a real
      // network request for it (there's no network in the test sandbox).
      cacheSymbolMeta('AAPL', 'USD');
      final accounts = testAccountManager();

      final today = DateTime.now();
      final yesterday = today.subtract(const Duration(days: 1));
      await seedTestCandle(
        'AAPL',
        DateTime(today.year - 1, today.month, today.day - 1),
        170,
      );
      await seedTestCandle(
        'AAPL',
        DateTime(today.year, today.month - 1, today.day),
        170,
      );
      await seedTestCandle('AAPL', yesterday, 180);
      await seedTestCandle('AAPL', today, 190);

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(800, 600);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await _pumpApp(tester, accounts);

      expect(find.text('AAPL'), findsOneWidget);
      expect(find.text('+11.76%'), findsOneWidget);

      await tester.tap(find.byKey(const Key('chart-period-5d')));
      await tester.pumpAndSettle();
      expect(find.text('+5.56%'), findsOneWidget);
      expect(find.text('+11.76%'), findsNothing);

      await tester.tap(find.byKey(const Key('chart-period-1y')));
      await tester.pumpAndSettle();
      expect(find.text('+11.76%'), findsOneWidget);

      await tester.tap(find.text('AAPL'));
      await tester.pumpAndSettle();

      expect(find.text('Favorite'), findsNothing);
      expect(
        tester
            .widget<FavoriteChartCard>(find.byType(FavoriteChartCard))
            .selected,
        isTrue,
      );
      final chart =
          tester.widget<MarketLineChart>(find.byType(MarketLineChart));
      expect(chart.series.single.name, 'AAPL');
      expect(chart.series.single.points.first.y, 0);
      expect(chart.series.single.points.last.y, greaterThan(0));
      final search = tester.widget<SearchBar>(find.byType(SearchBar));
      expect(search.controller!.text, isEmpty);

      await tester.tap(find.text('AAPL'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FavoriteChartCard>(find.byType(FavoriteChartCard))
            .selected,
        isFalse,
      );
      expect(find.byType(MarketLineChart), findsNothing);
      expect(find.text('AAPL'), findsOneWidget);
      final prefs = await SqliteSettings.getInstance();
      expect(prefs.getStringList('favoriteStocks'), ['AAPL']);
    },
  );

  testWidgets(
    'legacy single favoriteStock is migrated into favoriteStocks on load',
    (WidgetTester tester) async {
      await seedTestSqlite({
        'favoriteStock': 'MSFT',
        'favoriteName:MSFT': 'Microsoft',
      });
      cacheSymbolMeta('MSFT', 'USD');
      final accounts = testAccountManager();

      final today = DateTime.now();
      await seedTestCandle(
        'MSFT',
        DateTime(today.year - 1, today.month, today.day - 1),
        390,
      );
      await seedTestCandle('MSFT', today, 400);

      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(800, 600);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await _pumpApp(tester, accounts);

      expect(find.text('Microsoft'), findsOneWidget);

      final prefs = await SqliteSettings.getInstance();
      expect(prefs.getStringList('favoriteStocks'), ['MSFT']);
      expect(prefs.getString('favoriteStock'), null);
    },
  );
}
