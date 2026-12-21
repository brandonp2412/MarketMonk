import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/charts_page.dart';
import 'package:market_monk/settings_state.dart';
import 'package:provider/provider.dart';

import 'sqlite_test_support.dart';

void main() {
  for (final desktop in [false, true]) {
    testWidgets('empty chart import picker desktop=$desktop', (tester) async {
      await seedTestSqlite({
        'displayCurrency': 'USD',
        'chartPeriodYears': 0,
        'chartPeriodMonths': 1,
        'chartPeriodDays': 0,
      });
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize =
          desktop ? const Size(1200, 900) : const Size(390, 844);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final accounts = testAccountManager();
      await accounts.init();
      final fontPath = Platform.environment['MARKETMONK_IMPORT_FONT'];
      if (fontPath != null) {
        final loader = FontLoader('Preview');
        final font = ByteData.sublistView(File(fontPath).readAsBytesSync());
        loader.addFont(Future.value(font));
        await loader.load();
      }
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MultiProvider(
            providers: [
              ChangeNotifierProvider(
                create: (_) => SettingsState(
                  localCurrencyDetector: () async => 'USD',
                ),
              ),
              ChangeNotifierProvider.value(value: accounts),
            ],
            child: MaterialApp(
              theme: ThemeData(fontFamily: fontPath == null ? null : 'Preview'),
              home: const Scaffold(body: ChartsPage()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('No trades yet'), findsOneWidget);
      final search = find.text('Search stocks');
      final import = find.widgetWithText(OutlinedButton, 'Import');
      expect(search, findsOneWidget);
      expect(import, findsOneWidget);
      final searchCenter = tester.getCenter(search);
      final importCenter = tester.getCenter(import);
      expect(
        importCenter.dy > searchCenter.dy ||
            (importCenter.dy == searchCenter.dy &&
                importCenter.dx > searchCenter.dx),
        isTrue,
      );
      await tester.ensureVisible(import);
      await tester.tap(import);
      await tester.pumpAndSettle();
      expect(find.byType(desktop ? AlertDialog : BottomSheet), findsOneWidget);
      expect(find.text('Import database'), findsOneWidget);
      expect(find.text('Import CSV'), findsOneWidget);
      final screenshotDir =
          Platform.environment['MARKETMONK_IMPORT_SCREENSHOTS'];
      if (screenshotDir != null) {
        await tester.runAsync(() async {
          final image = await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(
            '$screenshotDir/import-${desktop ? 'desktop' : 'mobile'}.png',
          ).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.tap(find.text('Import CSV'));
      await tester.pumpAndSettle();
      expect(find.text('Select broker'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('No trades yet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
