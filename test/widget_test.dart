import 'dart:async';

import 'sqlite_test_support.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/accounts_page.dart';
import 'package:market_monk/bottom_nav.dart';
import 'package:market_monk/charts_page.dart';
import 'package:market_monk/holdings_page.dart';
import 'package:market_monk/main.dart';
import 'package:market_monk/portfolio_page.dart';
import 'package:market_monk/settings_page.dart';
import 'package:market_monk/settings_state.dart';
import 'package:provider/provider.dart';

Future<void> _disposeTestApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('App renders tab navigation', (WidgetTester tester) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();

    expect(find.text('Charts'), findsOneWidget);
    expect(find.bySemanticsLabel('Portfolio'), findsOneWidget);
    expect(find.bySemanticsLabel('Holdings'), findsOneWidget);
  });

  testWidgets('saved start page opens the matching tab on launch',
      (tester) async {
    await seedTestSqlite({'startPage': 2});
    final accounts = testAccountManager();
    final settings = SettingsState();
    await settings.initialized;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();

    expect(
      tester.widget<PageView>(find.byType(PageView)).controller!.initialPage,
      2,
    );
    expect(
      tester.widget<HoldingsPage>(find.byType(HoldingsPage)).isActive,
      isTrue,
    );
    await _disposeTestApp(tester);
  });

  testWidgets('holdings FAB clears the floating dock by the standard margin',
      (tester) async {
    await seedTestSqlite({'startPage': 2});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 850);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final accounts = testAccountManager();
    final settings = SettingsState();
    await settings.initialized;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pumpAndSettle();
    final fab = tester.getRect(find.byKey(const Key('holdings-add')));
    final dock = tester.getRect(find.byType(BottomNav));
    // The dock's visible surface starts 16 px inside its top padding.
    expect(dock.top + 16 - fab.bottom, closeTo(16, 1));
    await _disposeTestApp(tester);
  });

  testWidgets('mobile pages activate only after the slide settles',
      (tester) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();

    expect(
      tester
          .widget<PortfolioPage>(
            find.byType(PortfolioPage, skipOffstage: false),
          )
          .isActive,
      isFalse,
    );

    await tester.tap(find.byKey(const Key('PortfolioPage')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));

    expect(tester.widget<ChartsPage>(find.byType(ChartsPage)).isActive, isTrue);
    expect(
      tester.widget<PortfolioPage>(find.byType(PortfolioPage)).isActive,
      isFalse,
    );

    await tester.pumpAndSettle();
    expect(
      tester.widget<PortfolioPage>(find.byType(PortfolioPage)).isActive,
      isTrue,
    );

    await tester.fling(find.byType(PageView), const Offset(650, 0), 1200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      tester.widget<PortfolioPage>(find.byType(PortfolioPage)).isActive,
      isTrue,
    );
    await tester.pumpAndSettle();
    expect(tester.widget<ChartsPage>(find.byType(ChartsPage)).isActive, isTrue);
    await _disposeTestApp(tester);
  });

  testWidgets('default account cannot be renamed', (WidgetTester tester) async {
    await seedTestSqlite({});
    final accounts = testAccountManager();

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: accounts,
        child: const MaterialApp(home: AccountsPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Default'), findsOneWidget);
    expect(find.byTooltip('Rename account'), findsNothing);
    expect(find.byTooltip('Delete account'), findsNothing);
  });

  testWidgets(
    'adding account does not cause overlay assertion while MyApp rebuilds',
    (WidgetTester tester) async {
      await seedTestSqlite({});
      final accounts = testAccountManager();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => SettingsState()),
            ChangeNotifierProvider.value(value: accounts),
          ],
          child: const MyApp(),
        ),
      );
      await tester.pump();

      // Push AccountsPage directly onto MyApp's navigator to reproduce the
      // real scenario: AccountsPage is a child route inside the same Overlay
      // that MyApp's MaterialApp owns.
      final navContext = tester.element(find.byType(MyHomePage));
      unawaited(
        Navigator.of(
          navContext,
        ).push(MaterialPageRoute(builder: (_) => const AccountsPage())),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Add account'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'Test Account');
      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(accounts.accounts, contains('Test Account'));
    },
  );

  testWidgets('desktop width uses persistent side navigation', (tester) async {
    await seedTestSqlite({});
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final accounts = testAccountManager();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();

    expect(find.byType(DesktopNav), findsOneWidget);
    expect(find.byType(BottomNav), findsNothing);
    expect(find.text('Market Monk'), findsOneWidget);
    expect(tester.widget<DesktopNav>(find.byType(DesktopNav)).compact, isFalse);

    await tester.binding.setSurfaceSize(const Size(960, 900));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(DesktopNav), findsOneWidget);
    expect(find.byType(BottomNav), findsNothing);
    expect(tester.widget<DesktopNav>(find.byType(DesktopNav)).compact, isFalse);

    await tester.binding.setSurfaceSize(const Size(760, 900));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(DesktopNav), findsNothing);
    expect(find.byType(BottomNav), findsOneWidget);
  });

  testWidgets('desktop settings occupies the content pane, not a new route',
      (tester) async {
    await seedTestSqlite({});
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final accounts = testAccountManager();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('desktop-SettingsPage')));
    await tester.pumpAndSettle();

    expect(find.byType(DesktopNav), findsOneWidget);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byKey(const Key('settings-search')), findsOneWidget);
    expect(find.byType(PageView, skipOffstage: false), findsOneWidget);
    expect(tester.widget<DesktopNav>(find.byType(DesktopNav)).currentIndex, 3);
    expect(
      Navigator.of(tester.element(find.byType(MyHomePage))).canPop(),
      isFalse,
    );

    await tester.tap(find.byKey(const Key('desktop-HoldingsPage')));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.byType(SettingsPage, skipOffstage: false), findsOneWidget);
    expect(tester.widget<DesktopNav>(find.byType(DesktopNav)).currentIndex, 2);
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 2);

    await tester.tap(find.byKey(const Key('desktop-SettingsPage')));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);

    await tester.binding.setSurfaceSize(const Size(760, 900));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(DesktopNav), findsNothing);
    expect(find.byType(BottomNav), findsOneWidget);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(PageView), findsNothing);
    expect(tester.widget<BottomNav>(find.byType(BottomNav)).currentIndex, 2);
    await tester.tap(find.byKey(const Key('HoldingsPage')));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.byType(PageView), findsOneWidget);
    await _disposeTestApp(tester);
  });

  testWidgets('desktop tab changes immediately without animation',
      (tester) async {
    await seedTestSqlite({});
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final accounts = testAccountManager();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();

    final pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.controller!.page, 0);
    expect(find.byKey(const ValueKey('desktop-tab-transition')), findsNothing);

    await tester.tap(find.byKey(const Key('desktop-HoldingsPage')));

    expect(pageView.controller!.page, 2);
    expect(pageView.controller!.position.isScrollingNotifier.value, isFalse);
    expect(find.byKey(const ValueKey('desktop-tab-transition')), findsNothing);
  });

  testWidgets(
      'desktop holdings uses a desktop toolbar instead of mobile chrome',
      (tester) async {
    await seedTestSqlite({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final accounts = testAccountManager();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('desktop-HoldingsPage')));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(TextField), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    await _disposeTestApp(tester);
  });

  testWidgets(
      'open chart from a context action focuses the charts tab on desktop',
      (tester) async {
    await seedTestSqlite({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final accounts = testAccountManager();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => SettingsState()),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('desktop-PortfolioPage')));
    await tester.pump();
    expect(
      tester.widget<PortfolioPage>(find.byType(PortfolioPage)).isActive,
      isTrue,
    );

    ChartsFocusController.instance.focus('AAPL');
    await tester.pump();

    expect(
      tester.widget<ChartsPage>(find.byType(ChartsPage)).isActive,
      isTrue,
    );
    expect(find.byType(PortfolioPage), findsNothing);
    await _disposeTestApp(tester);
  });
}
