import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:market_monk/background_network_coordinator.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/main.dart';
import 'package:market_monk/market_data_store.dart';
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/sqlite_settings.dart';
import 'package:provider/provider.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Linux combined portfolio is readable at every period',
      (tester) async {
    final path = Platform.environment['MARKET_MONK_E2E_DATABASE']!;
    final shots = Platform.environment['MARKET_MONK_E2E_SHOTS'];
    final database = Database.connect(NativeDatabase(File(path)));
    setProfileDataDatabaseForTesting(database);
    setMarketDataDatabaseForTesting(database);
    await SqliteSettings.useInstance(SqliteSettings.load(database));
    backgroundNetworkCoordinator.observeAppLifecycle();
    final settings = SettingsState();
    await settings.initialized;
    final accounts = AccountManager();
    await accounts.init();
    accounts.selectCombinedPortfolio();
    final screenshotKey = GlobalKey();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 2400);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: RepaintBoundary(key: screenshotKey, child: const MyApp()),
      ),
    );
    Future<void> screenshot(String name) async {
      if (shots == null) return;
      final render = screenshotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final image = await render.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$shots/$name.png').writeAsBytes(data!.buffer.asUint8List());
      image.dispose();
    }

    await tester.pump(const Duration(milliseconds: 500));

    final chartsRow = find.byKey(const Key('chart-account-selector-combined'));
    final charts = Stopwatch()..start();
    var settled = 0;
    while (charts.elapsed < const Duration(minutes: 4) && settled < 40) {
      await tester.pump(const Duration(milliseconds: 250));
      final ready = chartsRow.evaluate().isNotEmpty &&
          backgroundNetworkCoordinator.activeRequestCount == 0;
      settled = ready ? settled + 1 : 0;
    }
    List<String> chartsTexts(Finder row) => [
          for (final element in find
              .descendant(of: row, matching: find.byType(Text))
              .evaluate())
            (element.widget as Text).data ?? '',
        ];
    final chartsCombined = chartsTexts(chartsRow);
    debugPrint('E2E charts combined: ${chartsCombined.join(' | ')}');
    await screenshot('charts');

    final nav = find.byKey(const Key('PortfolioPage')).hitTestable();
    if (nav.evaluate().isNotEmpty) {
      await tester.tap(nav);
    } else {
      await tester.tap(find.text('Portfolio').last);
    }

    final selector = find.byKey(const Key('portfolio-return-period'));
    final clock = Stopwatch()..start();
    var quiet = 0;
    while (clock.elapsed < const Duration(minutes: 4) && quiet < 12) {
      await tester.pump(const Duration(milliseconds: 250));
      final ready = selector.evaluate().isNotEmpty &&
          tester.widget<Slider>(selector).onChanged != null &&
          find.textContaining('FURTHEST').evaluate().isNotEmpty &&
          backgroundNetworkCoordinator.activeRequestCount == 0;
      quiet = ready ? quiet + 1 : 0;
    }
    debugPrint('E2E loaded in ${clock.elapsed.inSeconds}s');

    final total =
        tester.widget<Text>(find.byKey(const Key('combined-total-value'))).data;
    final problems = <String>[
      if (!chartsCombined.contains(total))
        'Charts and Portfolio disagree: $chartsCombined against $total',
    ];
    final stops = tester.widget<Slider>(selector).max.toInt();
    for (var index = 0; index <= stops; index++) {
      tester.widget<Slider>(selector).onChanged!(index.toDouble());
      await tester.pump(const Duration(milliseconds: 400));
      final label = tester
          .widget<Slider>(selector)
          .semanticFormatterCallback!(index.toDouble());
      final texts = [
        for (final element in find.byType(Text).evaluate())
          (element.widget as Text).data ?? '',
      ];
      debugPrint('E2E [$index] $label :: ${texts.join(' | ')}');
      if (texts.any((text) => text.contains('Unavailable'))) {
        problems.add('$label: unavailable');
      }
      if (texts.contains('—')) problems.add('$label: empty value');
      if (texts.contains('No holdings on this date')) {
        problems.add('$label: no holdings');
      }
      await screenshot('phone-$index');
    }
    tester.view.physicalSize = const Size(1400, 1100);
    await tester.pump(const Duration(seconds: 1));
    for (final page in ['desktop-ChartPage', 'desktop-PortfolioPage']) {
      await tester.tap(find.byKey(Key(page)).hitTestable());
      await tester.pump(const Duration(seconds: 1));
    }
    final resized = Stopwatch()..start();
    quiet = 0;
    while (resized.elapsed < const Duration(minutes: 2) && quiet < 12) {
      await tester.pump(const Duration(milliseconds: 250));
      final ready = selector.evaluate().length == 1 &&
          find.textContaining('FURTHEST').evaluate().isNotEmpty;
      quiet = ready ? quiet + 1 : 0;
    }
    for (var index = 0; index <= stops; index++) {
      tester.widget<Slider>(selector).onChanged!(index.toDouble());
      await tester.pump(const Duration(milliseconds: 400));
      await screenshot('desktop-$index');
    }
    expect(tester.takeException(), null);
    expect(problems, isEmpty);
  });
}
