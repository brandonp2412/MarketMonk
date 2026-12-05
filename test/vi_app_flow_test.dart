import 'dart:async';

import 'package:flutter/material.dart';
import 'package:market_monk/bottom_nav.dart';
import 'package:market_monk/edit_ticker_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/charts_page.dart';
import 'package:market_monk/holdings_page.dart';
import 'package:market_monk/main.dart';
import 'package:market_monk/portfolio_page.dart';
import 'package:market_monk/settings_page.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/vi_hotkeys.dart';
import 'package:market_monk/vi_navigation.dart';
import 'package:provider/provider.dart';

import 'sqlite_test_support.dart';

Future<void> _type(
  WidgetTester tester,
  LogicalKeyboardKey key,
  String char,
) async {
  await tester.sendKeyDownEvent(key, character: char);
  await tester.sendKeyUpEvent(key);
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('vi keys drive the whole desktop shell', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1600, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await seedTestSqlite({'startPage': 0});
    final accounts = testAccountManager();
    final settings = SettingsState();
    await settings.initialized;
    installDesktopViHotkeys(settings);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    bool active<T extends Widget>(bool Function(T) isActive) =>
        tester.widgetList<T>(find.byType(T)).any(isActive);

    expect(active<ChartsPage>((w) => w.isActive), isTrue);
    await _type(tester, LogicalKeyboardKey.digit2, '2');
    expect(active<PortfolioPage>((w) => w.isActive), isTrue, reason: '2');
    await _type(tester, LogicalKeyboardKey.digit3, '3');
    expect(active<HoldingsPage>((w) => w.isActive), isTrue, reason: '3');
    await _type(tester, LogicalKeyboardKey.digit1, '1');
    expect(active<ChartsPage>((w) => w.isActive), isTrue, reason: '1');
    await _type(tester, LogicalKeyboardKey.comma, ',');
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(active<SettingsPage>((w) => w.isActive), isTrue, reason: ',');
    await _type(tester, LogicalKeyboardKey.escape, '');
    expect(active<SettingsPage>((w) => w.isActive), isFalse, reason: 'esc');
    expect(ViNavigation.instance.target, isNotNull);
    await _type(tester, LogicalKeyboardKey.digit3, '3');
    final holdings = find.byType(HoldingsPage).first;
    unawaited(
      Navigator.of(tester.element(holdings)).push(
        MaterialPageRoute<void>(
          builder: (_) => const EditTickerPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(EditTickerPage), findsOneWidget);
    expect(find.byType(DesktopNav), findsOneWidget);
    expect(ViNavigation.instance.tabCanPop?.call(), isTrue);

    await _type(tester, LogicalKeyboardKey.slash, '/');
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SearchBar>(),
      isNotNull,
      reason: '/ focuses the first text field of the open page',
    );
    await _type(tester, LogicalKeyboardKey.escape, '');
    await _type(tester, LogicalKeyboardKey.escape, '');
    await tester.pumpAndSettle();
    expect(find.byType(EditTickerPage), findsNothing, reason: 'esc goes back');
    await _type(tester, LogicalKeyboardKey.digit1, '1');
    expect(active<ChartsPage>((w) => w.isActive), isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
