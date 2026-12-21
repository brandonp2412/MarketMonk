import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'device_region_currency_stub.dart'
    if (dart.library.io) 'device_region_currency_io.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:market_monk/exchange_rate_service.dart';
import 'package:market_monk/l10n/app_localizations.dart';
import 'package:market_monk/utils.dart';
import 'package:market_monk/logging.dart';
import 'package:market_monk/sqlite_settings.dart';
import 'package:market_monk/vi_keys.dart';

/// Golden monk icon color used as the default app theme seed.
const defaultSeedColor = Color(0xFFFFB52E);

int _colorToInt(Color color) =>
    ((color.a * 255).round() << 24) |
    ((color.r * 255).round() << 16) |
    ((color.g * 255).round() << 8) |
    (color.b * 255).round();

ViAction? _viActionByName(String name) {
  for (final action in ViAction.values) {
    if (action.name == name) return action;
  }
  return null;
}

bool _isSinglePrintableAscii(String label) =>
    label.length == 1 &&
    label.codeUnitAt(0) >= 0x20 &&
    label.codeUnitAt(0) <= 0x7E;

/// Display currencies supported by MarketMonk.
const supportedCurrencies = [
  'AUD',
  'BGN',
  'BRL',
  'CAD',
  'CHF',
  'CNY',
  'CZK',
  'DKK',
  'EUR',
  'GBP',
  'HKD',
  'HUF',
  'IDR',
  'ILS',
  'INR',
  'ISK',
  'JPY',
  'KRW',
  'MXN',
  'MYR',
  'NOK',
  'NZD',
  'PHP',
  'PLN',
  'RON',
  'SEK',
  'SGD',
  'THB',
  'TRY',
  'USD',
  'ZAR',
];

class SettingsState extends ChangeNotifier {
  final Future<http.Response> Function(Uri)? _rateFetcher;
  final Future<String?> Function()? _localCurrencyDetector;
  final Map<String, Future<void>> _rateRefreshes = {};
  late final Future<void> initialized;

  ThemeMode theme = ThemeMode.system;
  String? languageCode;
  bool systemColors = false;
  bool curveLines = false;
  bool showRollingAverage = false;
  bool showCandlesticks = false;
  double curveSmoothness = 0.35;
  String dateFormat = 'd/M/yy';
  Color seedColor = defaultSeedColor;
  String displayCurrency = 'USD';
  List<String> visibleCurrencies = ['USD'];
  bool pureBlack = false;
  bool hideDollarAmounts = false;
  int startPage = 0;
  bool showChartGridlines = false;
  bool fillChartArea = true;
  bool viModeEnabled = true;
  final Map<ViAction, String> viBindings =
      Map<ViAction, String>.of(kDefaultViBindings);

  SettingsState({
    Future<http.Response> Function(Uri)? rateFetcher,
    Future<String?> Function()? localCurrencyDetector,
  })  : _rateFetcher = rateFetcher,
        _localCurrencyDetector = localCurrencyDetector {
    initialized = init();
  }

  /// Locale selected by the user, or null to follow the device locale.
  Locale? get locale {
    final selectedLanguageCode = languageCode;
    if (selectedLanguageCode == null) return null;
    return AppLocalizations.supportedLocales.firstWhere(
      (locale) => AppLocalizations.localeKey(locale) == selectedLanguageCode,
    );
  }

  /// Returns the supported ISO 4217 currency for [locale], falling back to USD.
  static String currencyForLocale(Locale locale) {
    try {
      final code = NumberFormat.simpleCurrency(
        locale: locale.toString(),
      ).currencyName;
      if (code != null && supportedCurrencies.contains(code)) return code;
    } catch (_) {}
    return 'USD';
  }

  Future<String> _detectLocalCurrency() async {
    try {
      final detected = await (_localCurrencyDetector?.call() ??
          detectDeviceRegionCurrency());
      if (detected != null && supportedCurrencies.contains(detected)) {
        return detected;
      }
    } catch (_) {}

    return currencyForLocale(WidgetsBinding.instance.platformDispatcher.locale);
  }

  static List<String> _normalizeCurrencies(Iterable<String> currencies) {
    final normalized = <String>[];
    for (final code in currencies) {
      if (supportedCurrencies.contains(code) && !normalized.contains(code)) {
        normalized.add(code);
      }
    }
    if (normalized.isEmpty) normalized.add('USD');
    return normalized;
  }

  static List<String> _defaultVisibleCurrencies(String homeCurrency) =>
      _normalizeCurrencies([homeCurrency, 'USD']);

  Future<void> reloadAfterBackupImport() async {
    final prefs = await SqliteSettings.getInstance();
    await prefs.flush();
    await prefs.reload();
    await init();
  }

  Future<void> init() async {
    final prefs = await SqliteSettings.getInstance();
    final themeStr = prefs.getString('theme');

    switch (themeStr) {
      case 'ThemeMode.system':
        theme = ThemeMode.system;
        break;
      case 'ThemeMode.dark':
        theme = ThemeMode.dark;
        break;
      case 'ThemeMode.light':
        theme = ThemeMode.light;
        break;
      default:
        theme = ThemeMode.system;
        break;
    }

    final savedLanguageCode = prefs.getString('languageCode');
    final migratedLanguageCode = switch (true) {
      _ when savedLanguageCode == 'zh' => 'zh-Hans',
      _ when savedLanguageCode == 'pt' => 'pt-BR',
      _ => savedLanguageCode,
    };
    final supportedLanguageCodes = AppLocalizations.supportedLocales
        .map(AppLocalizations.localeKey)
        .toSet();
    languageCode = supportedLanguageCodes.contains(migratedLanguageCode)
        ? migratedLanguageCode
        : null;
    if (savedLanguageCode == 'zh') {
      await prefs.setString('languageCode', 'zh-Hans');
    } else if (savedLanguageCode == 'pt') {
      await prefs.setString('languageCode', 'pt-BR');
    }

    systemColors = prefs.getBool('systemColors') ?? false;
    curveLines = prefs.getBool('curveLines') ?? false;
    showRollingAverage = prefs.getBool('chartRollingAverage') ?? false;
    showCandlesticks = prefs.getBool('chartCandlesticks') ?? false;
    curveSmoothness = prefs.getDouble('curveSmoothness') ?? 0.35;
    dateFormat = prefs.getString('dateFormat') ?? 'd/M/yy';
    final colorVal = prefs.getInt('seedColor');
    seedColor = colorVal != null ? Color(colorVal) : defaultSeedColor;

    final homeCurrency = await _detectLocalCurrency();
    final savedCurrencies = prefs.getStringList('visibleCurrencies');
    visibleCurrencies = (savedCurrencies != null && savedCurrencies.isNotEmpty)
        ? _normalizeCurrencies(savedCurrencies)
        : _defaultVisibleCurrencies(homeCurrency);
    if (savedCurrencies != null &&
        !listEquals(savedCurrencies, visibleCurrencies)) {
      await prefs.setStringList('visibleCurrencies', visibleCurrencies);
    }

    pureBlack = prefs.getBool('pureBlack') ?? false;
    hideDollarAmounts = prefs.getBool('hideDollarAmounts') ?? false;
    maskCurrencyAmounts = hideDollarAmounts;
    final savedStartPage = prefs.getInt('startPage');
    startPage =
        savedStartPage != null && savedStartPage >= 0 && savedStartPage <= 2
            ? savedStartPage
            : 0;
    showChartGridlines = prefs.getBool('showChartGridlines') ?? false;
    fillChartArea = prefs.getBool('fillChartArea') ?? true;
    viModeEnabled = prefs.getBool('viModeEnabled') ?? true;
    final savedBindings = prefs.getString('viBindings');
    if (savedBindings != null) {
      try {
        final parsed = jsonDecode(savedBindings) as Map<String, dynamic>;
        for (final entry in parsed.entries) {
          final action = _viActionByName(entry.key);
          final label = entry.value;
          if (action == null ||
              label is! String ||
              !_isSinglePrintableAscii(label) ||
              viReservedKeys.contains(label)) {
            continue;
          }
          if (viBindings.containsValue(label)) continue;
          viBindings[action] = label;
        }
      } catch (_) {
        viBindings
          ..clear()
          ..addAll(kDefaultViBindings);
      }
    }

    displayCurrency = prefs.getString('displayCurrency') ?? homeCurrency;
    if (!visibleCurrencies.contains(displayCurrency)) {
      displayCurrency = visibleCurrencies.first;
    }
    for (final code in supportedCurrencies) {
      final cachedRate = readCachedUsdRate(code, prefs)?.rate;
      if (cachedRate != null && cachedRate.isFinite && cachedRate > 0) {
        allRatesFromUsd[code] = cachedRate;
      }
    }
    final cachedRate = readCachedUsdRate(displayCurrency, prefs)?.rate;
    _applyRate(displayCurrency, cachedRate);

    notifyListeners();
    talker.debug('Loaded application settings');

    runDetachedTask(
      _fetchAndApplyRate(displayCurrency),
      'Failed to refresh initial display exchange rate',
    );
  }

  void _applyRate(String currencyCode, double? rate) {
    currency = NumberFormat.simpleCurrency(name: currencyCode);
    if (currencyCode == 'USD') {
      allRatesFromUsd['USD'] = 1.0;
    } else if (rate != null && rate.isFinite && rate > 0) {
      allRatesFromUsd[currencyCode] = rate;
    } else {
      allRatesFromUsd.remove(currencyCode);
    }
  }

  Future<void> _fetchAndApplyRate(String currencyCode) {
    final existing = _rateRefreshes[currencyCode];
    if (existing != null) return existing;

    late final Future<void> future;
    future = _fetchAndApplyRateOnce(currencyCode).whenComplete(() {
      if (identical(_rateRefreshes[currencyCode], future)) {
        _rateRefreshes.removeWhere(
          (key, value) => key == currencyCode && identical(value, future),
        );
      }
    });
    _rateRefreshes[currencyCode] = future;
    return future;
  }

  Future<void> _fetchAndApplyRateOnce(String currencyCode) async {
    if (currencyCode == 'USD') {
      allRatesFromUsd['USD'] = 1.0;
      final prefs = await SqliteSettings.getInstance();
      await prefs.setDouble('exchangeRate_USD', 1.0);
      if (displayCurrency == currencyCode) {
        _applyRate('USD', 1.0);
        notifyListeners();
      }
      return;
    }
    try {
      final quote = await refreshUsdRate(currencyCode, fetcher: _rateFetcher);
      allRatesFromUsd[currencyCode] = quote.rate;
      if (displayCurrency == currencyCode) {
        _applyRate(currencyCode, quote.rate);
        notifyListeners();
      }
      talker.info('Refreshed display exchange rate via ${quote.provider}');
    } catch (error, stackTrace) {
      talker.handle(
        error,
        stackTrace,
        'Failed to refresh display exchange rate',
      );
    }
  }

  /// Persists the date pattern used throughout the interface.
  Future<void> setDateFormat(String value) async {
    dateFormat = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setString('dateFormat', value);
  }

  /// Persists whether charts interpolate between data points.
  Future<void> setCurveLines(bool value) async {
    curveLines = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setBool('curveLines', value);
  }

  Future<void> setShowRollingAverage(bool value) async {
    showRollingAverage = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setBool('chartRollingAverage', value);
  }

  Future<void> setShowCandlesticks(bool value) async {
    showCandlesticks = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setBool('chartCandlesticks', value);
  }

  /// Persists the dark-theme background preference.
  Future<void> setPureBlack(bool value) async {
    pureBlack = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setBool('pureBlack', value);
  }

  /// Persists whether monetary values are masked throughout the interface.
  Future<void> setHideDollarAmounts(bool value) async {
    hideDollarAmounts = value;
    maskCurrencyAmounts = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setBool('hideDollarAmounts', value);
  }

  /// Persists the interpolation strength used by charts.
  Future<void> setStartPage(int value) async {
    if (value < 0 || value > 2) return;
    startPage = value;
    notifyListeners();
    await (await SqliteSettings.getInstance()).setInt('startPage', value);
  }

  Future<void> setShowChartGridlines(bool value) async {
    showChartGridlines = value;
    notifyListeners();
    await (await SqliteSettings.getInstance())
        .setBool('showChartGridlines', value);
  }

  Future<void> setFillChartArea(bool value) async {
    fillChartArea = value;
    notifyListeners();
    await (await SqliteSettings.getInstance()).setBool('fillChartArea', value);
  }

  /// Persists whether vi key bindings are active.
  Future<void> setViModeEnabled(bool value) async {
    viModeEnabled = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setBool('viModeEnabled', value);
  }

  /// Persists a vi binding, swapping labels with the action that uses the new one.
  Future<void> setViBinding(ViAction action, String label) async {
    if (viReservedKeys.contains(label)) return;
    final swapped = viBindingsWithSwap(viBindings, action, label);
    viBindings
      ..clear()
      ..addAll(swapped);
    notifyListeners();
    await _persistViBindings();
  }

  /// Restores and persists the default vi bindings.
  Future<void> resetViBindings() async {
    viBindings
      ..clear()
      ..addAll(kDefaultViBindings);
    notifyListeners();
    await _persistViBindings();
  }

  Future<void> _persistViBindings() async {
    final encoded = jsonEncode(
      viBindings.map(
        (action, label) => MapEntry(action.name, label),
      ),
    );
    final prefs = await SqliteSettings.getInstance();
    await prefs.setString('viBindings', encoded);
  }

  Future<void> setCurveSmoothness(double value) async {
    curveSmoothness = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setDouble('curveSmoothness', value);
  }

  /// Persists whether the theme follows system-provided colors.
  Future<void> setSystemColors(bool value) async {
    systemColors = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setBool('systemColors', value);
  }

  /// Persists the selected theme before reporting completion.
  Future<void> setTheme(ThemeMode value) async {
    theme = value;
    notifyListeners();
    await (await SqliteSettings.getInstance())
        .setString('theme', value.toString());
  }

  Future<void> setLanguageCode(String? value) async {
    final isSupported = value == null ||
        AppLocalizations.supportedLocales.any(
          (locale) => AppLocalizations.localeKey(locale) == value,
        );
    if (!isSupported) return;

    languageCode = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    if (value == null) {
      await prefs.remove('languageCode');
    } else {
      await prefs.setString('languageCode', value);
    }
  }

  /// Persists the custom color used to generate the app theme.
  Future<void> setSeedColor(Color value) async {
    seedColor = value;
    notifyListeners();
    final prefs = await SqliteSettings.getInstance();
    await prefs.setInt('seedColor', _colorToInt(value));
  }

  Future<void> setVisibleCurrencies(List<String> currencies) async {
    visibleCurrencies = _normalizeCurrencies(currencies);
    final prefs = await SqliteSettings.getInstance();
    await prefs.setStringList('visibleCurrencies', visibleCurrencies);
    if (!visibleCurrencies.contains(displayCurrency)) {
      await _setDisplayCurrency(visibleCurrencies.first, prefs);
      return;
    }
    notifyListeners();
  }

  Future<void> setDisplayCurrency(String code) async {
    final prefs = await SqliteSettings.getInstance();
    await _setDisplayCurrency(code, prefs);
  }

  Future<void> _setDisplayCurrency(
    String code,
    SqliteSettings prefs,
  ) async {
    displayCurrency = code;
    final cachedRate = readCachedUsdRate(code, prefs)?.rate;
    _applyRate(
      code,
      cachedRate ??
          (prefs.getString('exchangeRateQuote_$code') == null
              ? allRatesFromUsd[code]
              : null),
    );
    notifyListeners();
    await prefs.setString('displayCurrency', code);
    runDetachedTask(
      _fetchAndApplyRate(code),
      'Failed to refresh display exchange rate',
    );
  }

  int tradesVersion = 0;
  bool syncInProgress = false;
  int syncCompleted = 0;
  int syncTotal = 0;
  int syncFailed = 0;
  String? syncingSymbol;
  String? lastSyncError;
  Future<void>? _activeTickerSync;

  double? get syncProgress => syncTotal == 0 ? null : syncCompleted / syncTotal;

  /// Increments [tradesVersion] to signal that portfolio data has changed.
  void notifyTradesImported() {
    tradesVersion++;
    notifyListeners();
    talker.debug('Notified listeners of a trade-data change');
  }

  /// Synchronizes [symbols] sequentially while exposing progress to the UI.
  /// Requests made during an active sync are queued and run afterwards.
  Future<void> syncTickers(
    Iterable<String> symbols,
    Future<void> Function(String symbol) sync,
  ) async {
    while (_activeTickerSync != null) {
      await _activeTickerSync;
    }

    final future = _runTickerSync(symbols, sync);
    _activeTickerSync = future;
    try {
      await future;
    } finally {
      if (identical(_activeTickerSync, future)) _activeTickerSync = null;
    }
  }

  Future<void> _runTickerSync(
    Iterable<String> symbols,
    Future<void> Function(String symbol) sync,
  ) async {
    final uniqueSymbols = symbols.toSet().toList()..sort();
    syncInProgress = true;
    syncCompleted = 0;
    syncTotal = uniqueSymbols.length;
    syncFailed = 0;
    syncingSymbol = null;
    lastSyncError = null;
    notifyListeners();

    for (final symbol in uniqueSymbols) {
      syncingSymbol = symbol;
      notifyListeners();
      try {
        await sync(symbol);
      } catch (error, stackTrace) {
        syncFailed++;
        lastSyncError = error.toString();
        talker.handle(error, stackTrace, 'Ticker sync failed for $symbol');
      } finally {
        syncCompleted++;
        notifyListeners();
      }
    }

    syncingSymbol = null;
    syncInProgress = false;
    tradesVersion++;
    notifyListeners();
    talker.info(
      'Ticker sync completed: $syncCompleted/$syncTotal, $syncFailed failed',
    );
  }
}
