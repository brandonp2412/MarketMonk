import 'dart:io';

import 'package:drift/drift.dart' hide Column;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/main.dart' as app;
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/market_data_store.dart';
import 'package:market_monk/settings_state.dart';
import 'package:provider/provider.dart';
import 'package:market_monk/sqlite_settings.dart';

Finder _navTab(String label) => find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == label &&
            widget.properties.button == true,
      ),
      matching: find.byType(GestureDetector),
    );

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 250));
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('Timed out waiting for expected widget');
}

Future<void> _pumpUntilGone(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 250));
    if (finder.evaluate().isEmpty) return;
  }
  fail('Timed out waiting for expected widget to disappear');
}

Widget _page({
  required SettingsState settings,
  required app.AccountManager accounts,
  required Widget child,
}) =>
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: accounts),
      ],
      child: MaterialApp(home: child),
    );

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('live IBKR works through settings and portfolio UI', (
    tester,
  ) async {
    const definedUrl = String.fromEnvironment('MARKET_MONK_IBKR_E2E_URL');
    const definedToken = String.fromEnvironment('MARKET_MONK_IBKR_E2E_TOKEN');
    final url = definedUrl.isNotEmpty
        ? definedUrl
        : Platform.environment['MARKET_MONK_IBKR_E2E_URL'] ?? '';
    final token = definedToken.isNotEmpty
        ? definedToken
        : Platform.environment['MARKET_MONK_IBKR_E2E_TOKEN'] ?? '';
    expect(url, isNotEmpty, reason: 'MARKET_MONK_IBKR_E2E_URL is required');
    expect(token, isNotEmpty, reason: 'MARKET_MONK_IBKR_E2E_TOKEN is required');

    final liveConfig = IbkrAccountConfig(
      enabled: true,
      baseUrl: url,
      token: token,
    );
    final expected = await IbkrApiClient(liveConfig).fetchPortfolio();
    final stocks = expected.positions
        .where(
          (position) => position.securityType == 'STK' && position.quantity > 0,
        )
        .toList();
    expect(stocks, isNotEmpty);
    final largest = stocks.reduce(
      (a, b) => (a.marketValue ?? 0) >= (b.marketValue ?? 0) ? a : b,
    );
    final alphabeticallyFirst = [...stocks]
      ..sort((a, b) => a.symbol.compareTo(b.symbol));
    final liveHistory = await IbkrApiClient(
      liveConfig,
    ).fetchHistoricalCandles(largest.symbol, years: 1);
    expect(liveHistory.candles.length, greaterThan(100));
    expect(liveHistory.candles.last.close, greaterThan(0));

    final database = Database.connect(NativeDatabase.memory());
    setProfileDataDatabaseForTesting(database);
    setMarketDataDatabaseForTesting(database);
    await database.upsertProfile(
      id: 'profile-default',
      name: 'Default',
      sortOrder: 0,
    );
    await database.setActiveProfileId('profile-default');
    await database.writeSetting(Database.legacyMigrationCompleteKey, true);
    await SqliteSettings.useInstance(SqliteSettings.load(database));
    addTearDown(() async {
      setProfileDataDatabaseForTesting(null);
      setMarketDataDatabaseForTesting(null);
      await database.close();
    });
    final settings = SettingsState();
    await settings.initialized;
    final accounts = app.AccountManager();
    await accounts.init();
    await accounts.setIbkrConfig('Default', const IbkrAccountConfig());

    await tester.pumpWidget(
      _page(
        settings: settings,
        accounts: accounts,
        child: const app.MyHomePage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Search stocks...'), findsOneWidget);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('Interactive Brokers'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Interactive Brokers'));
    await tester.pumpAndSettle();

    expect(find.text('Interactive Brokers — Default'), findsOneWidget);
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(0), url);
    await tester.enterText(fields.at(1), token);
    final enabledSwitch = find.widgetWithText(
      SwitchListTile,
      'Use IBKR portfolio data',
    );
    expect(enabledSwitch, findsOneWidget);
    if (!tester.widget<SwitchListTile>(enabledSwitch).value) {
      await tester.tap(enabledSwitch);
      await tester.pump();
    }

    await tester.tap(find.text('Test'));
    await _pumpUntil(tester, find.text('Connected to IBKR'));

    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await _pumpUntilGone(tester, find.text('Interactive Brokers — Default'));
    expect(accounts.ibkrConfigFor().enabled, isTrue);
    expect(accounts.ibkrConfigFor().baseUrl, url);
    final prefs = await SqliteSettings.getInstance();
    await prefs.setStringList('favoriteStocks', [largest.symbol]);
    expect(find.text('Search stocks...'), findsOneWidget);
    await tester.pump();

    await tester.tap(_navTab('Portfolio'));
    await _pumpUntil(tester, find.text(largest.symbol).hitTestable());

    await tester.tap(_navTab('Holdings'));
    await _pumpUntil(
      tester,
      find.text(alphabeticallyFirst.first.symbol).hitTestable(),
    );

    await tester.tap(_navTab('Charts'));
    await tester.pumpAndSettle();
    expect(find.text('Search stocks...'), findsOneWidget);
    await _pumpUntil(tester, find.text('Default'));
    expect(
      find.text('No trades yet.\nSearch for a stock above to get started.'),
      findsNothing,
    );
    await _pumpUntil(tester, find.text(largest.symbol));
    await tester.tap(find.text(largest.symbol).first);
    await _pumpUntil(
      tester,
      find.textContaining('period change'),
      timeout: const Duration(seconds: 60),
    );

    final storedCandles = await (database.candles.select()
          ..where((candle) => candle.symbol.equals(largest.symbol)))
        .get();
    expect(storedCandles.length, greaterThan(100));
    expect(
      prefs.getBool('ibkrHistorySeeded:$url:Default:${largest.symbol}'),
      isTrue,
    );
  });
}
