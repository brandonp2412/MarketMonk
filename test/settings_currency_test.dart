import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:market_monk/settings_state.dart';
import 'package:market_monk/utils.dart';
import 'sqlite_test_support.dart';
import 'test_log_support.dart';

http.Response frankfurterResponse(String code, double rate) => http.Response(
      jsonEncode({
        'date': DateTime.now().toUtc().toIso8601String().substring(0, 10),
        'base': 'USD',
        'quote': code,
        'rate': rate,
      }),
      200,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await seedTestSqlite({
      'visibleCurrencies': ['GBP', 'NZD', 'USD'],
      'displayCurrency': 'GBP',
      'exchangeRate_GBP': 0.8,
      'exchangeRate_NZD': 1.6,
      'exchangeRate_USD': 1.0,
    });
    allRatesFromUsd
      ..clear()
      ..['USD'] = 1.0;
    currency = NumberFormat.simpleCurrency(name: 'USD');
    maskCurrencyAmounts = false;
  });

  test('startup restores cached account currencies while displaying USD',
      () async {
    final prefs = await SqliteSettings.getInstance();
    await prefs.setString('displayCurrency', 'USD');
    final settings = SettingsState();
    await settings.initialized;
    expect(settings.displayCurrency, 'USD');
    expect(allRatesFromUsd['NZD'], 1.6);
    expect(allRatesFromUsd['GBP'], .8);
  });

  test('locale currency detection respects the device region', () {
    expect(SettingsState.currencyForLocale(const Locale('en', 'NZ')), 'NZD');
    expect(SettingsState.currencyForLocale(const Locale('en', 'GB')), 'GBP');
    expect(SettingsState.currencyForLocale(const Locale('en', 'US')), 'USD');
  });

  testWidgets(
      'device region currency takes precedence over language-format locale',
      (tester) async {
    await seedTestSqlite({});
    tester.binding.platformDispatcher.localeTestValue =
        const Locale('en', 'GB');
    addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);

    final settings = SettingsState(
      localCurrencyDetector: () async => 'NZD',
      rateFetcher: (_) async => frankfurterResponse('NZD', 1.6),
    );
    await settings.initialized;

    expect(settings.displayCurrency, 'NZD');
    expect(settings.visibleCurrencies, ['NZD', 'USD']);
    expect(currency.currencyName, 'NZD');
  });

  testWidgets('fresh install uses the Flutter device locale', (tester) async {
    await seedTestSqlite({});
    tester.binding.platformDispatcher.localeTestValue =
        const Locale('en', 'NZ');
    addTearDown(tester.binding.platformDispatcher.clearLocaleTestValue);

    final settings = SettingsState(
      rateFetcher: (_) async => frankfurterResponse('NZD', 1.6),
    );
    await settings.initialized;

    expect(settings.displayCurrency, 'NZD');
    expect(settings.visibleCurrencies, ['NZD', 'USD']);
    expect(currency.currencyName, 'NZD');
  });

  test('restoring a Linux backup updates the active web currency', () async {
    final settings = SettingsState(
      localCurrencyDetector: () async => 'USD',
      rateFetcher: (_) async => frankfurterResponse('NZD', 1.7),
    );
    await settings.initialized;
    expect(settings.displayCurrency, 'GBP');
    expect(currency.currencyName, 'GBP');

    await testDatabase.writeSetting('displayCurrency', 'NZD');
    await testDatabase.writeSetting('visibleCurrencies', [
      'EUR',
      'NZD',
      'USD',
    ]);
    await testDatabase.writeSetting('exchangeRate_NZD', 1.7);
    expect(settings.displayCurrency, 'GBP');

    await settings.reloadAfterBackupImport();

    final prefs = await SqliteSettings.getInstance();
    expect(prefs.getString('displayCurrency'), 'NZD');
    expect(settings.displayCurrency, 'NZD');
    expect(settings.visibleCurrencies, ['EUR', 'NZD', 'USD']);
    expect(currency.currencyName, 'NZD');
    expect(exchangeRate, 1.7);
    expect(fmtCurrency(100), currency.format(170));
  });

  test('removing the active currency immediately activates the fallback',
      () async {
    final settings = SettingsState();
    await settings.initialized;

    expect(settings.displayCurrency, 'GBP');
    expect(currency.currencyName, 'GBP');

    await settings.setVisibleCurrencies(['NZD', 'USD']);

    expect(settings.displayCurrency, 'NZD');
    expect(currency.currencyName, 'NZD');
    expect(exchangeRate, 1.6);

    final prefs = await SqliteSettings.getInstance();
    expect(prefs.getString('displayCurrency'), 'NZD');
  });

  test('single saved currency stays enabled without USD', () async {
    await seedTestSqlite({
      'visibleCurrencies': ['NZD'],
      'displayCurrency': 'NZD',
      'exchangeRate_NZD': 1.6,
    });

    final settings = SettingsState();
    await settings.initialized;

    expect(settings.visibleCurrencies, ['NZD']);
    expect(settings.displayCurrency, 'NZD');
    expect(currency.currencyName, 'NZD');
    expect(exchangeRate, 1.6);
    expect(fmtCurrency(10), currency.format(16));
    final prefs = await SqliteSettings.getInstance();
    expect(prefs.getStringList('visibleCurrencies'), ['NZD']);
  });

  test('USD can be disabled and all values use the remaining currency',
      () async {
    final settings = SettingsState();
    await settings.initialized;

    await settings.setVisibleCurrencies(['NZD']);

    expect(settings.visibleCurrencies, ['NZD']);
    expect(settings.displayCurrency, 'NZD');
    expect(currency.currencyName, 'NZD');
    expect(exchangeRate, 1.6);
    expect(fmtCurrency(10), currency.format(16));
    final prefs = await SqliteSettings.getInstance();
    expect(prefs.getStringList('visibleCurrencies'), ['NZD']);
  });

  test('changing display currency switches the formatter immediately',
      () async {
    final settings = SettingsState();
    await settings.initialized;

    await settings.setDisplayCurrency('USD');

    expect(settings.displayCurrency, 'USD');
    expect(currency.currencyName, 'USD');
    expect(exchangeRate, 1.0);
  });

  test('hide dollar amounts persists and masks shared currency formatters',
      () async {
    final settings = SettingsState();
    await settings.initialized;

    await settings.setHideDollarAmounts(true);

    expect(settings.hideDollarAmounts, isTrue);
    expect(maskCurrencyAmounts, isTrue);
    expect(fmtCurrency(123.45), '••••');
    expect(fmtCompactCurrency(12345), '••••');
    expect(fmtNativeCurrency(123.45, 'USD'), '••••');
    final prefs = await SqliteSettings.getInstance();
    expect(prefs.getBool('hideDollarAmounts'), isTrue);

    await settings.setHideDollarAmounts(false);
    expect(maskCurrencyAmounts, isFalse);
    expect(fmtCurrency(123.45), isNot('••••'));
  });

  test('stale exchange-rate responses cannot restore an old currency',
      () async {
    final gbpResponse = Completer<http.Response>();
    final nzdResponse = Completer<http.Response>();
    final settings = SettingsState(
      rateFetcher: (uri) {
        final target = uri.pathSegments.last;
        if (target == 'GBP') return gbpResponse.future;
        if (target == 'NZD') return nzdResponse.future;
        return Future.value(http.Response('{"rates":{}}', 200));
      },
    );
    await settings.initialized;

    await settings.setDisplayCurrency('NZD');
    nzdResponse.complete(frankfurterResponse('NZD', 1.7));
    await Future<void>.delayed(Duration.zero);

    gbpResponse.complete(frankfurterResponse('GBP', 0.8));
    await Future<void>.delayed(Duration.zero);

    expect(settings.displayCurrency, 'NZD');
    expect(currency.currencyName, 'NZD');
    expect(exchangeRate, 1.7);
  });

  test('display-rate refreshes coalesce duplicate callers', () async {
    await seedTestSqlite({
      'visibleCurrencies': ['NZD', 'USD'],
      'displayCurrency': 'USD',
      'exchangeRate_USD': 1.0,
    });
    final response = Completer<http.Response>();
    var calls = 0;
    final settings = SettingsState(
      rateFetcher: (uri) {
        if (uri.pathSegments.last != 'NZD') {
          return Future.value(http.Response('{"rates":{}}', 200));
        }
        calls++;
        return response.future;
      },
    );
    await settings.initialized;

    await Future.wait([
      settings.setDisplayCurrency('NZD'),
      settings.setDisplayCurrency('NZD'),
    ]);

    expect(calls, 1);
    response.complete(frankfurterResponse('NZD', 1.7));
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(allRatesFromUsd['NZD'], 1.7);
  });

  test('failed display-rate refresh can be retried', () async {
    silenceTalkerForTest();
    await seedTestSqlite({
      'visibleCurrencies': ['NZD', 'USD'],
      'displayCurrency': 'USD',
      'exchangeRate_USD': 1.0,
    });
    var calls = 0;
    final settings = SettingsState(
      rateFetcher: (uri) async {
        if (uri.pathSegments.last != 'NZD') {
          return http.Response('{"rates":{}}', 200);
        }
        calls++;
        if (calls == 1) throw StateError('temporary failure');
        return frankfurterResponse('NZD', 1.8);
      },
    );
    await settings.initialized;

    await settings.setDisplayCurrency('NZD');
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);

    await settings.setDisplayCurrency('NZD');
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(calls, 2);
    expect(allRatesFromUsd['NZD'], 1.8);
  });

  test('ticker sync reports progress and refreshes portfolio data', () async {
    final settings = SettingsState();
    await settings.initialized;
    final synced = <String>[];
    final initialVersion = settings.tradesVersion;

    await settings.syncTickers(['MSFT', 'AAPL', 'AAPL'], (symbol) async {
      synced.add(symbol);
    });

    expect(synced, ['AAPL', 'MSFT']);
    expect(settings.syncInProgress, isFalse);
    expect(settings.syncCompleted, 2);
    expect(settings.syncTotal, 2);
    expect(settings.syncFailed, 0);
    expect(settings.syncingSymbol, isNull);
    expect(settings.syncProgress, 1.0);
    expect(settings.tradesVersion, initialVersion + 1);
  });

  test('ticker sync continues after an individual ticker fails', () async {
    silenceTalkerForTest();
    final settings = SettingsState();
    await settings.initialized;
    final synced = <String>[];

    await settings.syncTickers(['AAPL', 'FAIL', 'MSFT'], (symbol) async {
      synced.add(symbol);
      if (symbol == 'FAIL') throw StateError('network failed');
    });

    expect(synced, ['AAPL', 'FAIL', 'MSFT']);
    expect(settings.syncCompleted, 3);
    expect(settings.syncFailed, 1);
    expect(settings.lastSyncError, contains('network failed'));
    expect(settings.syncInProgress, isFalse);
  });

  test('ticker sync queues requests made while another sync is running',
      () async {
    final settings = SettingsState();
    await settings.initialized;
    final synced = <String>[];
    final firstStarted = Completer<void>();
    final releaseFirst = Completer<void>();

    final first = settings.syncTickers(['AAPL'], (symbol) async {
      synced.add(symbol);
      firstStarted.complete();
      await releaseFirst.future;
    });
    await firstStarted.future;
    final second = settings.syncTickers(['MSFT'], (symbol) async {
      synced.add(symbol);
    });

    expect(synced, ['AAPL']);
    releaseFirst.complete();
    await Future.wait([first, second]);

    expect(synced, ['AAPL', 'MSFT']);
    expect(settings.syncInProgress, isFalse);
  });
}
