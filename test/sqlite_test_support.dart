import 'sqlite_test_executor_native.dart'
    if (dart.library.js_interop) 'sqlite_test_executor_web.dart';
import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/legacy_preferences_migration.dart';
import 'package:market_monk/main.dart';
import 'package:market_monk/market_data_store.dart';
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/sqlite_settings.dart';
import 'package:market_monk/utils.dart';

export 'package:market_monk/sqlite_settings.dart';

Database? _profileDataTestDatabase;

/// Seeds isolated real SQLite stores from a legacy fixture.
Future<void> seedTestSqlite(Map<String, Object?> values) async {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final profileData = Database.connect(
    DatabaseConnection(
      createTestExecutor(),
      closeStreamsSynchronously: true,
    ),
  );
  _profileDataTestDatabase = profileData;
  setProfileDataDatabaseForTesting(profileData);
  setMarketDataDatabaseForTesting(profileData);

  await seedDatabaseFromLegacyValues(
    values: values,
    database: profileData,
  );
  await profileData.writeSetting(sqliteMigrationCompleteKey, true);
  await profileData.writeSetting(legacyAppStateMigrationCompleteKey, true);
  await profileData.writeSetting(Database.legacyMigrationCompleteKey, true);

  await SqliteSettings.useInstance(SqliteSettings.load(profileData));
  addTearDown(() async {
    setProfileDataDatabaseForTesting(null);
    setMarketDataDatabaseForTesting(null);
    _profileDataTestDatabase = null;
    // Exchange rates are global, so one test's rates would change the next.
    allRatesFromUsd
      ..clear()
      ..['USD'] = 1.0;
    await profileData.close();
  });
}

Database get testDatabase {
  final database = _profileDataTestDatabase;
  if (database == null) {
    throw StateError('seedTestSqlite must be called first');
  }
  return database;
}

Future<void> ensureTestProfile(String name) async {
  final database = _profileDataTestDatabase;
  if (database == null) {
    throw StateError('seedTestSqlite must be called first');
  }
  if (await database.readProfileByName(name) != null) return;
  final profiles = await database.readProfiles();
  await database.upsertProfile(
    id: ['test-profile', profiles.length + 1].join('-'),
    name: name,
    sortOrder: profiles.length,
  );
}

Future<void> seedTestCandle(
  String symbol,
  DateTime date,
  double close,
) async {
  final database = _profileDataTestDatabase;
  if (database == null) {
    throw StateError('seedTestSqlite must be called first');
  }
  await database.upsertCandle(
    symbol: symbol,
    date: date,
    open: close,
    high: close,
    low: close,
    close: close,
    volume: 0,
    adjClose: close,
  );
}

Future<void> seedTestTrade({
  String accountName = 'Default',
  required String symbol,
  required String name,
  required double quantity,
  required double price,
  required String tradeType,
  required DateTime tradeDate,
  double realizedPL = 0,
  double commission = 0,
}) async {
  final database = _profileDataTestDatabase;
  if (database == null) {
    throw StateError('seedTestSqlite must be called first');
  }
  final profile = await database.readProfileByName(accountName);
  if (profile == null) {
    throw StateError('Unknown test profile: $accountName');
  }
  await database.addTrade(
    profileId: profile.id,
    symbol: symbol,
    name: name,
    quantity: quantity,
    price: price,
    tradeType: tradeType,
    tradeDate: tradeDate,
    realizedPL: realizedPL,
    commission: commission,
  );
}

/// Shares the in-memory unified database with the settings test fixture.
AccountManager testAccountManager() => AccountManager(
      database: _profileDataTestDatabase!,
    );
