import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/holdings_page.dart';
import 'package:market_monk/charts_page.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/manual_cash.dart';
import 'package:market_monk/portfolio_page.dart';
import 'package:market_monk/portfolio_period_performance.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/unified_database_backup.dart';
import 'package:market_monk/utils.dart';
import 'package:market_monk/web_database_backup.dart';
import 'package:provider/provider.dart';

import 'sqlite_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = File(
      'flutter/engine/src/flutter/txt/third_party/fonts/Roboto-Regular.ttf',
    );
    if (!await font.exists()) return;
    final loader = FontLoader('Roboto')
      ..addFont(font.readAsBytes().then(ByteData.sublistView));
    await loader.load();
    final icons = File(
      'flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
    if (await icons.exists()) {
      final materialIcons = FontLoader('MaterialIcons')
        ..addFont(icons.readAsBytes().then(ByteData.sublistView));
      await materialIcons.load();
    }
  });

  test(
      'cash flows are neutral, rate is informational and only paid interest adds gain',
      () async {
    await seedTestSqlite({});
    final profile = (await testDatabase.readProfileByName('Default'))!;
    final start = DateTime(2025, 1, 3);
    final deposit = DateTime(2025, 2, 3);
    final withdrawal = DateTime(2025, 3, 3);
    final interest = DateTime(2025, 4, 3);
    final end = DateTime(2025, 5, 3);
    Future<void> save(
      DateTime date,
      double amount, {
      int? id,
      bool paidInterest = false,
    }) =>
        cashRepository.save(
          profileId: profile.id,
          holdingId: id,
          currency: 'eur',
          label: 'Savings',
          interestRate: 4.25,
          date: date,
          amount: amount,
          isInterest: paidInterest,
        );
    await save(start, 1000);
    final id = (await cashRepository.read(profile.id)).single.details.id;
    await save(deposit, 200, id: id);
    await save(withdrawal, -100, id: id);
    await save(interest, 12, id: id, paidInterest: true);
    await expectLater(save(start, -1500, id: id), throwsFormatException);

    final holdings = await cashRepository.read(profile.id);
    expect(holdings.single.balanceAt(start), 1000);
    expect(holdings.single.balanceAt(end), 1112);
    expect(holdings.single.details.interestRate, 4.25);
    final oldRate = allRatesFromUsd['EUR'];
    allRatesFromUsd['EUR'] = 0.5;
    addTearDown(() {
      if (oldRate == null) {
        allRatesFromUsd.remove('EUR');
      } else {
        allRatesFromUsd['EUR'] = oldRate;
      }
    });
    final valuation = await CashValuation.load(
      holdings,
      [start, deposit, withdrawal, interest, end],
      now: end,
      rateLoader: (_, __) async => 1,
    );
    expect(valuation.performanceAt(withdrawal, 'USD')!.gain, 0);
    expect(valuation.performanceAt(end, 'EUR')!.gain, 12);
    final performance = portfolioPeriodPerformance(
      startingValue: valuation.valueUsd(start)!,
      endingValue: valuation.valueUsd(end)!,
      startDate: start,
      endDate: end,
      cashFlows: valuation.flowsUsd(),
    );
    expect(performance!.gain, 1124);
    expect(performance.basis, 1100);
  });

  test(
      'manual cash and history round-trip through both backups and cascade on deletion',
      () async {
    await seedTestSqlite({});
    final profile = (await testDatabase.readProfileByName('Default'))!;
    await cashRepository.save(
      profileId: profile.id,
      currency: 'USD',
      label: 'Savings',
      interestRate: null,
      date: DateTime(2025),
      amount: 120,
      isInterest: false,
    );
    final directory =
        await Directory.systemTemp.createTemp('market-monk-cash-');
    addTearDown(() => directory.delete(recursive: true));
    final snapshot = await snapshotUnifiedDatabase(
      testDatabase,
      File('${directory.path}/backup.sqlite'),
    );
    final web = await exportWebDatabaseBackup(testDatabase);
    Future<void> removeProfile() async {
      await testDatabase.deleteProfile(profile.id);
      expect(await cashRepository.read(profile.id), isEmpty);
      expect(
        await testDatabase.select(testDatabase.manualCashAdjustments).get(),
        isEmpty,
      );
    }

    await removeProfile();
    await restoreUnifiedDatabase(testDatabase, snapshot);
    expect(
      (await cashRepository.read(profile.id)).single.balanceAt(DateTime.now()),
      120,
    );
    await removeProfile();
    await importWebDatabaseBackup(testDatabase, web);
    expect(
      (await cashRepository.read(profile.id)).single.balanceAt(DateTime.now()),
      120,
    );
  });

  testWidgets(
      'cash and IBKR NAV combine once in the portfolio and chart summaries',
      (tester) async {
    await seedTestSqlite({'displayCurrency': 'USD'});
    final accounts = testAccountManager();
    await accounts.init();
    await accounts.addAccount('Broker');
    final broker = accounts.ibkrConfigFor('Broker').copyWith(enabled: true);
    await accounts.setIbkrConfig('Broker', broker);
    await accounts.cachePortfolio(
      'Broker',
      [],
      const IbkrAccountValue(value: 300, currency: 'USD'),
      netLiquidationUsd: 300,
      cashBalance: const IbkrAccountValue(value: 300, currency: 'USD'),
      cashUsd: 300,
    );
    final now = DateTime.now();
    final id = (await testDatabase.readProfileByName('Default'))!.id;
    Future<void> save(
      DateTime date,
      double amount, {
      int? holding,
      bool interest = false,
    }) =>
        cashRepository.save(
          profileId: id,
          holdingId: holding,
          currency: 'USD',
          label: 'Rainy day savings',
          interestRate: 4,
          date: date,
          amount: amount,
          isInterest: interest,
        );
    await save(DateTime(now.year, now.month, now.day - 35), 100);
    final holding = (await cashRepository.read(id)).single.details.id;
    await save(
      DateTime(now.year, now.month, now.day - 20),
      25,
      holding: holding,
    );
    await save(
      DateTime(now.year, now.month, now.day - 8),
      -15,
      holding: holding,
    );
    await save(
      DateTime(now.year, now.month, now.day - 1),
      5,
      holding: holding,
      interest: true,
    );
    final settings = SettingsState();
    await settings.initialized;
    addTearDown(settings.dispose);
    addTearDown(accounts.dispose);
    Future<void> show(Widget home) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: accounts),
            ChangeNotifierProvider.value(value: settings),
          ],
          child: MaterialApp(home: home),
        ),
      );
      await tester.pumpAndSettle();
    }

    accounts.selectCombinedPortfolio();
    await show(const PortfolioPage());
    expect(find.byKey(const Key('combined-total-value')), findsOneWidget);
    expect(find.text('\$415.00'), findsOneWidget);

    await show(const Scaffold(body: ChartsPage()));
    final manualRow = find.byKey(const Key('chart-account-selector-Default'));
    expect(
      find.descendant(of: manualRow, matching: find.text('\$115.00')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: manualRow, matching: find.text('+\$5.00')),
      findsOneWidget,
    );
    final combinedRow =
        find.byKey(const Key('chart-account-selector-combined'));
    expect(
      find.descendant(of: combinedRow, matching: find.text('\$415.00')),
      findsOneWidget,
    );
  });

  for (final desktop in [false, true]) {
    final layout = desktop ? 'desktop' : 'mobile';
    testWidgets('create and display cash on $layout', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize =
          desktop ? const Size(1280, 820) : const Size(430, 850);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await seedTestSqlite({'displayCurrency': 'USD'});
      final accounts = testAccountManager();
      await accounts.init();
      final settings = SettingsState();
      await settings.initialized;
      addTearDown(settings.dispose);
      addTearDown(accounts.dispose);
      Future<void> show(Widget child) async {
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: settings),
              ChangeNotifierProvider.value(value: accounts),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                fontFamily: 'Roboto',
                colorSchemeSeed: Colors.teal,
              ),
              home: child,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(HoldingsPage(positionsLoader: (_) async => []));
      expect(find.byTooltip('Add cash'), findsNothing);
      final add = find.byKey(const Key('holdings-add'));
      expect(add, findsOneWidget);
      if (!desktop) {
        expect(tester.getRect(add).bottom, closeTo(850 - 16, 1));
      }
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.text('Trade'), findsOneWidget);
      expect(find.text('Cash'), findsOneWidget);
      await tester.tap(find.text('Cash'));
      await tester.pumpAndSettle();
      expect(find.text('Add cash'), findsOneWidget);
      expect(
        find.text('For reference. Record interest when it is paid.'),
        findsNothing,
      );
      Finder field(String label) => find.byWidgetPredicate(
            (widget) =>
                widget is TextField && widget.decoration?.labelText == label,
          );
      await tester.enterText(field('Label (optional)'), 'Rainy day savings');
      await tester.enterText(field('Annual rate (optional)'), '4.25');
      await tester.enterText(field('Opening balance'), '1250');
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      Future<void> selectDate(DateTime date) async {
        await tester.tap(find.byIcon(Icons.calendar_today_outlined));
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.edit_outlined));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byType(DatePickerDialog),
            matching: find.byType(TextField),
          ),
          '${date.month}/${date.day}/${date.year}',
        );
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
      }

      await selectDate(DateTime(2025, 6, 15));
      await selectDate(DateTime.now());
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Rainy day savings'), findsOneWidget);
      expect(find.text('USD 1250.00'), findsOneWidget);

      await tester.tap(find.text('Rainy day savings'));
      await tester.pumpAndSettle();
      expect(find.text('Manage cash'), findsOneWidget);
      await tester.tap(find.text('Deposit'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Interest').last);
      await tester.pumpAndSettle();
      await tester.enterText(field('Amount'), '10');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('USD 1260.00'), findsOneWidget);

      await show(const PortfolioPage());
      expect(find.text('Rainy day savings'), findsOneWidget);
      expect(find.textContaining('1,260'), findsWidgets);
    });
  }
}
