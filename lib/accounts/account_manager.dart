import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:market_monk/native_sqlite_file.dart';
import 'package:material_ui/material_ui.dart';
import 'package:market_monk/background_network_coordinator.dart';
import 'package:market_monk/backup_archive.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/ibkr_api.dart';
import 'package:market_monk/legacy_database_source.dart';
import 'package:market_monk/legacy_profile_database.dart' as legacy;
import 'package:market_monk/legacy_profile_import.dart';
import 'package:market_monk/logging.dart';
import 'package:market_monk/historical_valuations.dart';
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/sqlite_settings.dart';
import 'package:market_monk/unified_database_backup.dart';
import 'package:market_monk/native_backup_layout.dart';
import 'package:market_monk/sqlite_backup_export.dart';
import 'package:market_monk/utils.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class CachedPortfolioData {
  final List<Position> positions;
  final IbkrAccountValue? netLiquidation;
  final double? netLiquidationUsd;
  final IbkrAccountValue? cashBalance;
  final double? cashUsd;
  final bool cashChecked;
  final DateTime? asOfDate;
  final DateTime cachedAt;

  const CachedPortfolioData({
    required this.positions,
    required this.netLiquidation,
    this.netLiquidationUsd,
    this.cashBalance,
    this.cashUsd,
    this.cashChecked = true,
    this.asOfDate,
    required this.cachedAt,
  });

  Map<String, dynamic> toJson() => {
        'positions': positions
            .map(
              (position) => {
                'symbol': position.symbol,
                'name': position.name,
                'nativeCurrency': position.nativeCurrency,
                'netShares': position.netShares,
                'avgCost': position.avgCost,
                'currentPrice': position.currentPrice,
                'firstBuyDate': position.firstBuyDate.toIso8601String(),
                'lastBuyDate': position.lastBuyDate.toIso8601String(),
                'brokerMarketValue': position.brokerMarketValue,
                'brokerUnrealizedPL': position.brokerUnrealizedPL,
                'brokerRealizedPL': position.brokerRealizedPL,
              },
            )
            .toList(),
        'netLiquidation': netLiquidation == null
            ? null
            : {
                'value': netLiquidation!.value,
                'currency': netLiquidation!.currency,
              },
        'netLiquidationUsd': netLiquidationUsd,
        'cashBalance': cashBalance == null
            ? null
            : {
                'value': cashBalance!.value,
                'currency': cashBalance!.currency,
              },
        'cashUsd': cashUsd,
        'cashChecked': cashChecked,
        'asOfDate': asOfDate?.toIso8601String(),
        'cachedAt': cachedAt.toIso8601String(),
      };

  factory CachedPortfolioData.fromJson(Map<String, dynamic> json) {
    final rawNetLiquidation = json['netLiquidation'];
    final rawCash = json['cashBalance'];
    return CachedPortfolioData(
      positions: (json['positions'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(
            (position) => Position(
              symbol: position['symbol'] as String? ?? '',
              name: position['name'] as String? ?? '',
              nativeCurrency: position['nativeCurrency'] as String? ?? 'USD',
              netShares: (position['netShares'] as num?)?.toDouble() ?? 0,
              avgCost: (position['avgCost'] as num?)?.toDouble() ?? 0,
              currentPrice: (position['currentPrice'] as num?)?.toDouble() ?? 0,
              firstBuyDate: DateTime.tryParse(
                    position['firstBuyDate'] as String? ?? '',
                  ) ??
                  DateTime.fromMillisecondsSinceEpoch(0),
              lastBuyDate:
                  DateTime.tryParse(position['lastBuyDate'] as String? ?? '') ??
                      DateTime.fromMillisecondsSinceEpoch(0),
              brokerMarketValue:
                  (position['brokerMarketValue'] as num?)?.toDouble(),
              brokerUnrealizedPL:
                  (position['brokerUnrealizedPL'] as num?)?.toDouble(),
              brokerRealizedPL:
                  (position['brokerRealizedPL'] as num?)?.toDouble(),
            ),
          )
          .where((position) => position.symbol.isNotEmpty)
          .toList(),
      netLiquidation: rawNetLiquidation is Map<String, dynamic>
          ? IbkrAccountValue(
              value: (rawNetLiquidation['value'] as num?)?.toDouble() ?? 0,
              currency: rawNetLiquidation['currency'] as String? ?? '',
            )
          : null,
      netLiquidationUsd: (json['netLiquidationUsd'] as num?)?.toDouble(),
      cashBalance: rawCash is Map<String, dynamic>
          ? IbkrAccountValue(
              value: (rawCash['value'] as num?)?.toDouble() ?? 0,
              currency: rawCash['currency'] as String? ?? '',
            )
          : null,
      cashUsd: (json['cashUsd'] as num?)?.toDouble(),
      cashChecked: json['cashChecked'] == true,
      asOfDate: DateTime.tryParse(json['asOfDate'] as String? ?? ''),
      cachedAt: DateTime.tryParse(json['cachedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

class CachedIbkrPerformanceData {
  final IbkrPerformanceSeries series;
  final DateTime cachedAt;

  const CachedIbkrPerformanceData({
    required this.series,
    required this.cachedAt,
  });

  Map<String, dynamic> toJson() => {
        'series': series.toJson(),
        'cachedAt': cachedAt.toIso8601String(),
      };

  factory CachedIbkrPerformanceData.fromJson(Map<String, dynamic> json) =>
      CachedIbkrPerformanceData(
        series: IbkrPerformanceSeries.fromJson(
          json['series'] as Map<String, dynamic>,
        ),
        cachedAt: DateTime.tryParse(json['cachedAt'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );
}

class CachedIbkrTradeHistoryData {
  final IbkrTradeHistory history;
  final DateTime cachedAt;

  const CachedIbkrTradeHistoryData({
    required this.history,
    required this.cachedAt,
  });

  Map<String, dynamic> toJson() => {
        'history': history.toJson(),
        'cachedAt': cachedAt.toIso8601String(),
      };

  factory CachedIbkrTradeHistoryData.fromJson(Map<String, dynamic> json) =>
      CachedIbkrTradeHistoryData(
        history: IbkrTradeHistory.fromJson(
          json['history'] as Map<String, dynamic>,
        ),
        cachedAt: DateTime.tryParse(json['cachedAt'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );
}

/// Manages named portfolio profiles in the unified SQLite database.
/// Account switches update profile identity/state without replacing the runtime database.
class AccountManager extends ChangeNotifier {
  List<String> accounts = ['Default'];
  String activeAccount = 'Default';
  bool _combinedPortfolioSelected = false;

  bool get combinedPortfolioSelected => _combinedPortfolioSelected;

  List<String> get visibleAccounts =>
      accounts.where((name) => !isAccountHidden(name)).toList();

  void selectCombinedPortfolio() {
    _combinedPortfolioSelected = true;
    notifyListeners();
  }

  int ibkrRefreshVersion = 0;
  final Set<String> _hiddenProfileIds = {};

  bool isAccountHidden(String name) =>
      _hiddenProfileIds.contains(_profileIdsByName[name]);

  Future<void> setAccountHidden(String name, bool hidden) =>
      _serializeStorage(() async {
        final profileId = _profileIdsByName[name];
        if (profileId == null) return;
        final updated = {..._hiddenProfileIds};
        if (hidden) {
          updated.add(profileId);
        } else {
          updated.remove(profileId);
        }
        final prefs = await SqliteSettings.getInstance();
        await prefs.setStringList('hiddenChartProfileIds', updated.toList());
        _hiddenProfileIds
          ..clear()
          ..addAll(updated);
        notifyListeners();
      });
  final Map<String, IbkrAccountConfig> _ibkrConfigs = {};
  static const ibkrPortfolioCacheMaxAge =
      BackgroundNetworkCoordinator.ibkrPortfolioFreshness;
  static const ibkrPerformanceCacheMaxAge =
      BackgroundNetworkCoordinator.ibkrPerformanceFreshness;
  static const ibkrTradeHistoryCacheMaxAge = Duration(minutes: 15);

  final Map<String, CachedPortfolioData> _portfolioCache = {};
  final Map<String, CachedIbkrTradeHistoryData> _ibkrTradeHistoryCache = {};
  final Map<String, Map<String, CachedIbkrPerformanceData>>
      _ibkrPerformanceCache = {};

  /// Loads the profile registry, credentials and caches from SQLite.
  Future<void> init() async {
    final prefs = await SqliteSettings.getInstance();
    _hiddenProfileIds
      ..clear()
      ..addAll(prefs.getStringList('hiddenChartProfileIds') ?? []);
    _ibkrConfigs.clear();
    _portfolioCache.clear();
    _ibkrTradeHistoryCache.clear();
    _ibkrPerformanceCache.clear();
    _profileIdsByName.clear();

    var legacyAccounts = prefs.getStringList('accounts') ?? ['Default'];
    if (!legacyAccounts.contains('Default')) {
      legacyAccounts = ['Default', ...legacyAccounts];
    }
    var legacyActive = prefs.getString('activeAccount') ?? 'Default';
    if (!legacyAccounts.contains(legacyActive)) {
      talker.warning(
        'Saved active portfolio account no longer exists; using Default',
      );
      legacyActive = 'Default';
    }

    var profiles = await _database.readProfiles();
    if (profiles.isEmpty) {
      for (var index = 0; index < legacyAccounts.length; index++) {
        final account = legacyAccounts[index];
        final profileId =
            account == 'Default' ? 'profile-default' : 'profile-legacy-$index';
        _profileIdsByName[account] = profileId;
        await _database.upsertProfile(
          id: profileId,
          name: account,
          sortOrder: index,
        );
      }
      activeAccount = legacyActive;
      await _database.setActiveProfileId(activeProfileId);
      profiles = await _database.readProfiles();
    } else if (!profiles.any((profile) => profile.name == 'Default')) {
      await _database.upsertProfile(
        id: 'profile-default',
        name: 'Default',
        sortOrder: 0,
      );
      profiles = await _database.readProfiles();
    }

    accounts = profiles.map((profile) => profile.name).toList();
    for (final profile in profiles) {
      _profileIdsByName[profile.name] = profile.id;
    }

    await HistoricalValuationBook.migrateStoredProfiles(
      prefs,
      _profileIdsByName,
    );
    final savedProfileId = await _database.readActiveProfileId();
    activeAccount = 'Default';
    for (final profile in profiles) {
      if (profile.id == savedProfileId) {
        activeAccount = profile.name;
        break;
      }
    }
    if (savedProfileId == null ||
        _profileIdsByName[activeAccount] != savedProfileId) {
      await _database.setActiveProfileId(activeProfileId);
    }

    await prefs.setProfiles(accounts, activeAccount);
    for (final account in accounts) {
      await _loadProfileState(account);
    }

    talker.info('Loaded ${accounts.length} portfolio accounts');
  }

  Future<void> _loadProfileState(String account) async {
    final profileId = _profileIdsByName[account];
    if (profileId == null) return;

    _ibkrConfigs.remove(account);
    _portfolioCache.remove(account);
    _ibkrTradeHistoryCache.remove(account);
    _ibkrPerformanceCache.remove(account);

    final config = await _database.readIbkrSettings(profileId);
    if (config != null) {
      _ibkrConfigs[account] = IbkrAccountConfig(
        enabled: config.enabled,
        baseUrl: config.baseUrl,
        token: config.token,
      );
    }

    final entries = await _database.readIbkrCaches(profileId);
    for (final entry in entries) {
      try {
        final value = json.decode(entry.payloadJson) as Map<String, dynamic>;
        if (entry.kind == 'portfolio' && entry.cacheKey == 'snapshot') {
          _portfolioCache[account] = CachedPortfolioData.fromJson(value);
        } else if (entry.kind == 'trades' && entry.cacheKey == 'history') {
          final cached = CachedIbkrTradeHistoryData.fromJson(value);
          if (cached.history.available)
            _ibkrTradeHistoryCache[account] = cached;
        } else if (entry.kind == 'performance') {
          _ibkrPerformanceCache.putIfAbsent(account, () => {})[entry.cacheKey] =
              CachedIbkrPerformanceData.fromJson(value);
        }
      } catch (error, stack) {
        talker.handle(error, stack, 'Skipped malformed SQLite IBKR cache');
      }
    }
  }

  AccountManager({Database? database})
      : _database = database ?? profileDataDatabase;

  final Database _database;
  final Map<String, String> _profileIdsByName = {};
  Future<void>? _pendingStorage;

  String? profileIdForAccount(String name) => _profileIdsByName[name];

  String get activeProfileId =>
      _profileIdsByName[activeAccount] ?? 'profile-default';

  Future<T> _serializeStorage<T>(Future<T> Function() operation) {
    final previous = _pendingStorage;
    final result = previous == null
        ? Future<T>.sync(operation)
        : previous.then((_) => operation());
    late final Future<void> pending;
    void release() {
      if (identical(_pendingStorage, pending)) _pendingStorage = null;
    }

    pending = result.then<void>(
      (_) => release(),
      onError: (Object _, StackTrace __) => release(),
    );
    _pendingStorage = pending;
    return result;
  }

  /// Returns the IBKR connection associated with [name], or the active account.
  IbkrAccountConfig ibkrConfigFor([String? name]) =>
      _ibkrConfigs[name ?? activeAccount] ?? const IbkrAccountConfig();

  CachedPortfolioData? portfolioCacheFor([String? name]) =>
      _portfolioCache[name ?? activeAccount];

  bool isPortfolioCacheFresh(
    String name, {
    Duration maxAge = ibkrPortfolioCacheMaxAge,
  }) {
    final cached = _portfolioCache[name];
    return cached != null &&
        backgroundNetworkCoordinator.isTimestampFresh(cached.cachedAt, maxAge);
  }

  IbkrTradeHistory? ibkrTradeHistoryCacheFor(String name) =>
      _ibkrTradeHistoryCache[name]?.history;

  bool isIbkrTradeHistoryCacheFresh(String name) {
    final cached = _ibkrTradeHistoryCache[name];
    return cached != null &&
        backgroundNetworkCoordinator.isTimestampFresh(
          cached.cachedAt,
          ibkrTradeHistoryCacheMaxAge,
        );
  }

  /// Stores only successful broker trade-history responses for offline display.
  Future<void> cacheIbkrTradeHistory(String name, IbkrTradeHistory history) =>
      history.available
          ? _serializeStorage(() async {
              final profileId = _profileIdsByName[name];
              if (profileId == null) return;
              final cached = CachedIbkrTradeHistoryData(
                history: history,
                cachedAt: DateTime.now(),
              );
              await _database.writeIbkrCache(
                profileId: profileId,
                kind: 'trades',
                cacheKey: 'history',
                payloadJson: json.encode(cached.toJson()),
                cachedAt: cached.cachedAt,
              );
              _ibkrTradeHistoryCache[name] = cached;
            })
          : Future<void>.value();

  IbkrPerformanceSeries? ibkrPerformanceCacheFor(String name, String period) =>
      _ibkrPerformanceCache[name]?[period]?.series;

  bool isIbkrPerformanceCacheFresh(
    String name,
    String period, {
    Duration maxAge = ibkrPerformanceCacheMaxAge,
  }) {
    final cached = _ibkrPerformanceCache[name]?[period];
    return cached != null &&
        backgroundNetworkCoordinator.isTimestampFresh(cached.cachedAt, maxAge);
  }

  /// Persists a performance series in its owning profile database.
  Future<void> cacheIbkrPerformance(
    String name,
    IbkrPerformanceSeries series,
  ) =>
      _serializeStorage(() => _cacheIbkrPerformance(name, series));

  Future<void> _cacheIbkrPerformance(
    String name,
    IbkrPerformanceSeries series,
  ) async {
    final profileId = _profileIdsByName[name];
    if (profileId == null) return;
    final cached = CachedIbkrPerformanceData(
      series: series,
      cachedAt: DateTime.now(),
    );
    await _database.writeIbkrCache(
      profileId: profileId,
      kind: 'performance',
      cacheKey: series.period,
      payloadJson: json.encode(cached.toJson()),
      cachedAt: cached.cachedAt,
    );
    _ibkrPerformanceCache.putIfAbsent(name, () => {})[series.period] = cached;
  }

  /// Persists a portfolio snapshot in its owning profile database.
  Future<void> cachePortfolio(
    String name,
    List<Position> positions,
    IbkrAccountValue? netLiquidation, {
    double? netLiquidationUsd,
    IbkrAccountValue? cashBalance,
    double? cashUsd,
    DateTime? asOfDate,
  }) =>
      _serializeStorage(
        () => _cachePortfolio(
          name,
          positions,
          netLiquidation,
          netLiquidationUsd: netLiquidationUsd,
          cashBalance: cashBalance,
          cashUsd: cashUsd,
          asOfDate: asOfDate,
        ),
      );

  Future<void> _cachePortfolio(
    String name,
    List<Position> positions,
    IbkrAccountValue? netLiquidation, {
    double? netLiquidationUsd,
    IbkrAccountValue? cashBalance,
    double? cashUsd,
    DateTime? asOfDate,
  }) async {
    final profileId = _profileIdsByName[name];
    if (profileId == null) return;
    final cached = CachedPortfolioData(
      positions: List.unmodifiable(positions),
      netLiquidation: netLiquidation,
      netLiquidationUsd: netLiquidationUsd,
      cashBalance: cashBalance,
      cashUsd: cashUsd,
      asOfDate: asOfDate,
      cachedAt: DateTime.now(),
    );
    await _database.writeIbkrCache(
      profileId: profileId,
      kind: 'portfolio',
      cacheKey: 'snapshot',
      payloadJson: json.encode(cached.toJson()),
      cachedAt: cached.cachedAt,
    );
    _portfolioCache[name] = cached;
  }

  /// Saves the connection and invalidates its caches in one SQLite transaction.
  Future<void> setIbkrConfig(String name, IbkrAccountConfig config) =>
      _serializeStorage(() => _setIbkrConfig(name, config));

  Future<void> _setIbkrConfig(String name, IbkrAccountConfig config) async {
    final profileId = _profileIdsByName[name];
    if (profileId == null) return;
    final changed = _ibkrConfigs[name] != config;
    await _database.transaction(() async {
      await _database.writeIbkrSettings(
        profileId: profileId,
        enabled: config.enabled,
        baseUrl: config.baseUrl,
        token: config.token,
      );
      if (changed) await _database.deleteIbkrCache(profileId);
    });
    _ibkrConfigs[name] = config;
    if (changed) {
      _portfolioCache.remove(name);
      _ibkrTradeHistoryCache.remove(name);
      _ibkrPerformanceCache.remove(name);
    }
    ibkrRefreshVersion++;
    notifyListeners();
  }

  /// Signals kept-alive portfolio pages to fetch a fresh IBKR snapshot.
  void requestIbkrRefresh() {
    ibkrRefreshVersion++;
    notifyListeners();
  }

  /// Switches the active portfolio and persists the selection in SQLite.
  Future<void> switchAccount(String name) =>
      _serializeStorage(() => _switchAccount(name));

  Future<void> _switchAccount(String name) async {
    if (name == activeAccount) {
      if (_combinedPortfolioSelected) {
        _combinedPortfolioSelected = false;
        notifyListeners();
      }
      return;
    }
    final profileId = _profileIdsByName[name];
    if (profileId == null) {
      talker.warning('Ignored switch to an unknown portfolio account');
      return;
    }

    _combinedPortfolioSelected = false;
    activeAccount = name;
    clearAllSyncCache();
    notifyListeners();
    talker.info('Switched active portfolio account');

    await _database.setActiveProfileId(profileId);
    final prefs = await SqliteSettings.getInstance();
    if (activeAccount == name) {
      await prefs.setString('activeAccount', name);
    }
  }

  /// Replaces the active profile, reloading its credentials and cached state.
  Future<void> importDatabase(File sourceFile) =>
      _serializeStorage(() => _importDatabase(sourceFile));

  Future<void> _importDatabase(File sourceFile) async {
    final temp = await (await getTemporaryDirectory()).createTemp(
      'market-monk-profile-import-',
    );
    try {
      final copy = await sourceFile.copy(p.join(temp.path, 'profile.sqlite'));
      await _importStagedProfile(copy);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<void> _importStagedProfile(File file) async {
    final source =
        legacy.LegacyProfileDatabase.connect(openNativeSqliteFile(file));
    try {
      await importLegacyProfile(_database, source, activeProfileId);
    } finally {
      await source.close();
    }
    await _loadProfileState(activeAccount);
    clearAllSyncCache();
    notifyListeners();
    talker.info('Imported SQLite profile into unified database');
  }

  Future<File> exportSqliteDatabase(Directory directory) =>
      _serializeStorage(() async {
        final prefs = await SqliteSettings.getInstance();
        await prefs.flush();
        return snapshotUnifiedDatabase(
          _database,
          File(p.join(directory.path, sqliteBackupFileName)),
        );
      });

  Future<bool> importSqliteDatabase(File sourceFile) =>
      _serializeStorage(() async {
        final directory = await (await getTemporaryDirectory()).createTemp(
          'market-monk-sqlite-restore-',
        );
        try {
          final snapshot = await sourceFile.copy(
            p.join(directory.path, 'restore.sqlite'),
          );
          if (!await isUnifiedBackupSqlite(snapshot)) {
            await _importStagedProfile(snapshot);
            return false;
          }
          final prefs = await SqliteSettings.getInstance();
          await prefs.flush();
          await restoreUnifiedDatabase(_database, snapshot);
          await _refreshRestoredState();
          return true;
        } finally {
          await directory.delete(recursive: true);
        }
      });

  /// Restores current or legacy backups, rolling back on restore errors.
  Future<void> importBackup(File sourceFile) =>
      _serializeStorage(() => _importBackup(sourceFile));

  Future<void> _importBackup(File sourceFile) async {
    final temporaryDirectory = await getTemporaryDirectory();
    final workingDirectory = await temporaryDirectory.createTemp(
      'market-monk-restore-',
    );
    try {
      final restored = await extractMarketMonkBackupArchive(
        archiveFile: sourceFile,
        workingDirectory: workingDirectory,
      );
      await _applyRestoredBackup(restored);
    } finally {
      if (await workingDirectory.exists()) {
        await workingDirectory.delete(recursive: true);
      }
    }
  }

  Future<void> _applyRestoredBackup(MarketMonkBackupContents restored) async {
    final logical = restored.logical;
    final storage = restored.storage;
    if (storage.layout == MarketMonkBackupStorageLayout.unifiedDatabase) {
      await restoreUnifiedDatabase(
        _database,
        storage.unifiedDatabase!,
        expectedProfiles: logical.profiles,
        expectedActiveProfile: logical.activeProfile,
      );
    } else {
      await _restoreLegacyArchive(restored);
    }
    await _refreshRestoredState();
  }

  Future<void> _refreshRestoredState() async {
    final prefs = await SqliteSettings.getInstance();
    await prefs.reload();
    await init();
    clearAllSyncCache();
    notifyListeners();
    talker.info('Restored full Market Monk backup');
  }

  Future<void> _restoreLegacyArchive(MarketMonkBackupContents restored) async {
    final logical = restored.logical;
    final files = restored.storage.profileDatabases;
    final snapshot = await readLegacyDatabaseSnapshot(
      readSettings: () async => logical.settings,
      readProfileNames: () async => logical.profiles,
      readActiveProfile: () async => logical.activeProfile,
      openProfileDatabase: (name) async {
        final file = files[name];
        if (file == null) {
          throw const FormatException('Missing profile database in backup');
        }
        return legacy.LegacyProfileDatabase.connect(openNativeSqliteFile(file));
      },
    );
    await _database.migrateLegacySnapshot(snapshot, replaceExisting: true);
  }

  Future<void> _deleteLegacyProfileDatabase(String name) async {
    try {
      final directory = await getApplicationSupportDirectory();
      final path = p.join(directory.path, databaseFileNameForAccount(name));
      for (final suffix in ['', '-wal', '-shm']) {
        final file = File('$path$suffix');
        if (await file.exists()) await file.delete();
      }
    } catch (error, stackTrace) {
      talker.handle(
        error,
        stackTrace,
        'Failed to remove retired profile database for $name',
      );
    }
  }

  void _validateProfileName(String name) {
    if (name.isEmpty || name.contains('/') || name.contains(r'\')) {
      throw ArgumentError.value(name, 'name', 'Invalid profile name');
    }
  }

  /// Adds a named profile to the persisted registry.
  Future<void> addAccount(String name) =>
      _serializeStorage(() => _addAccount(name));

  Future<void> _addAccount(String name) async {
    if (accounts.contains(name)) return;
    _validateProfileName(name);

    final seed = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    var profileId = 'profile-$seed';
    var suffix = 0;
    while (_profileIdsByName.containsValue(profileId)) {
      suffix++;
      profileId = 'profile-$seed-$suffix';
    }

    final updated = [...accounts, name];
    await _database.upsertProfile(
      id: profileId,
      name: name,
      sortOrder: updated.length - 1,
    );
    _profileIdsByName[name] = profileId;

    final prefs = await SqliteSettings.getInstance();
    await prefs.setProfiles(updated, activeAccount);
    accounts = updated;
    WidgetsBinding.instance.addPostFrameCallback((_) => notifyListeners());
    talker.info('Added portfolio account');
  }

  /// Moves the profile database and updates its persisted name.
  Future<void> renameAccount(String oldName, String newName) =>
      _serializeStorage(() => _renameAccount(oldName, newName));

  Future<void> _renameAccount(String oldName, String newName) async {
    if (oldName == 'Default' || newName.isEmpty || accounts.contains(newName)) {
      return;
    }
    final profileId = _profileIdsByName[oldName];
    if (profileId == null) return;
    _validateProfileName(newName);

    final index = accounts.indexOf(oldName);
    await _database.upsertProfile(
      id: profileId,
      name: newName,
      sortOrder: index,
    );

    accounts = accounts
        .map((account) => account == oldName ? newName : account)
        .toList();
    _profileIdsByName.remove(oldName);
    _profileIdsByName[newName] = profileId;

    final ibkrConfig = _ibkrConfigs.remove(oldName);
    if (ibkrConfig != null) _ibkrConfigs[newName] = ibkrConfig;
    final cachedPortfolio = _portfolioCache.remove(oldName);
    if (cachedPortfolio != null) _portfolioCache[newName] = cachedPortfolio;
    final cachedPerformance = _ibkrPerformanceCache.remove(oldName);
    if (cachedPerformance != null) {
      _ibkrPerformanceCache[newName] = cachedPerformance;
    }

    if (activeAccount == oldName) {
      activeAccount = newName;
      clearAllSyncCache();
    }
    final prefs = await SqliteSettings.getInstance();
    await prefs.setProfiles(accounts, activeAccount);
    WidgetsBinding.instance.addPostFrameCallback((_) => notifyListeners());
    talker.info('Renamed portfolio account');
  }

  /// Removes a profile and all of its persisted credentials and caches.
  Future<void> deleteAccount(String name) =>
      _serializeStorage(() => _deleteAccount(name));

  Future<void> _deleteAccount(String name) async {
    if (name == 'Default') return;
    final profileId = _profileIdsByName[name];
    if (profileId == null) return;

    if (activeAccount == name) await _switchAccount('Default');
    await _database.deleteProfile(profileId);
    await _deleteLegacyProfileDatabase(name);

    accounts = accounts.where((account) => account != name).toList();
    _profileIdsByName.remove(name);
    _ibkrConfigs.remove(name);
    _portfolioCache.remove(name);
    _ibkrPerformanceCache.remove(name);

    final prefs = await SqliteSettings.getInstance();
    await prefs.setProfiles(accounts, activeAccount);
    notifyListeners();
    talker.info('Deleted portfolio account');
  }
}
