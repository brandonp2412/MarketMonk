import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:market_monk/background_network_coordinator.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/main.dart';
import 'package:market_monk/market_chart_loading.dart';
import 'package:market_monk/market_data_store.dart';
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/sqlite_settings.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

// flutter drive --profile -d linux --driver=test_driver/perf_driver.dart
//   --target=integration_test/charts_scroll_perf_test.dart
// MARKET_MONK_PERF_WIDGETS=1 traces each widget build, layout and paint.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Charts page scrolls smoothly at phone size', (tester) async {
    final path = Platform.environment['MARKET_MONK_E2E_DATABASE'] ??
        '${Platform.environment['HOME']}/.local/share/com.codesail.market_monk/market-monk.unified.sqlite';
    final database = Database.connect(NativeDatabase(File(path)));
    setProfileDataDatabaseForTesting(database);
    setMarketDataDatabaseForTesting(database);
    await SqliteSettings.useInstance(SqliteSettings.load(database));
    backgroundNetworkCoordinator.observeAppLifecycle();
    final settings = SettingsState();
    await settings.initialized;
    final accounts = AccountManager();
    await accounts.init();
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.8125;
    tester.view.padding = const FakeViewPadding(top: 110, bottom: 63);
    addTearDown(() {
      tester.view.reset();
      debugProfileBuildsEnabled = false;
      debugProfileLayoutsEnabled = false;
      debugProfilePaintsEnabled = false;
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: accounts),
        ],
        child: const MyApp(),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byKey(const Key('ChartPage')));
    await tester.pump(const Duration(seconds: 8));
    final period = Platform.environment['MARKET_MONK_PERF_PERIOD'];
    if (period != null) {
      await tester.tap(find.byKey(Key('chart-period-$period')));
      await tester.pump(const Duration(seconds: 8));
    }
    final settle = Stopwatch()..start();
    while (find.byType(MarketChartLoading).evaluate().isNotEmpty &&
        settle.elapsed < const Duration(seconds: 90)) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    final widgetTrace =
        Platform.environment['MARKET_MONK_PERF_WIDGETS'] != null;
    debugProfileBuildsEnabled = widgetTrace;
    debugProfileLayoutsEnabled = widgetTrace;
    debugProfilePaintsEnabled = widgetTrace;

    var idleFrames = 0;
    void countFrames(List<ui.FrameTiming> timings) =>
        idleFrames += timings.length;
    SchedulerBinding.instance.addTimingsCallback(countFrames);
    await binding.traceAction(
      () => Future<void>.delayed(const Duration(seconds: 3)),
      reportKey: 'charts_idle',
    );
    SchedulerBinding.instance.removeTimingsCallback(countFrames);
    final loading = find.byType(MarketChartLoading).evaluate().isNotEmpty;
    debugPrint('Charts idle frames in 3s: $idleFrames, loading: $loading');

    final list = find.byKey(const Key('charts-main-scroll'));
    await binding.traceAction(
      () async {
        for (var i = 0; i < 6; i++) {
          await tester.timedDrag(
            list,
            const Offset(0, -500),
            const Duration(milliseconds: 600),
          );
          await tester.pump(const Duration(milliseconds: 600));
          await tester.timedDrag(
            list,
            const Offset(0, 500),
            const Duration(milliseconds: 600),
          );
          await tester.pump(const Duration(milliseconds: 600));
        }
        for (var i = 0; i < 4; i++) {
          await tester.fling(list, const Offset(0, -400), 2500);
          await tester.pump(const Duration(seconds: 1));
          await tester.fling(list, const Offset(0, 400), 2500);
          await tester.pump(const Duration(seconds: 1));
        }
      },
      reportKey: 'charts_scroll',
    );
  });
}
