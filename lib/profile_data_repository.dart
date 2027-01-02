import 'package:drift/drift.dart' show Value;
import 'package:market_monk/database.dart';

Database? _profileDataDatabase;

Database get profileDataDatabase => _profileDataDatabase ??= Database();

ProfileDataRepository get profileDataRepository =>
    ProfileDataRepository(profileDataDatabase);

/// Closes a database that failed to open, so the next attempt starts fresh.
Future<void> resetProfileDataDatabase() async {
  final database = _profileDataDatabase;
  _profileDataDatabase = null;
  try {
    await database?.close();
  } catch (_) {}
}

void setProfileDataDatabaseForTesting(Database? database) {
  _profileDataDatabase = database;
}

class ProfileTradeWrite {
  final String symbol;
  final String name;
  final double quantity;
  final double price;
  final String tradeType;
  final DateTime tradeDate;
  final double realizedPL;
  final double commission;
  final String? rawCurrency;
  final double? usdRateAtTrade;
  final int? brokerConid;

  const ProfileTradeWrite({
    required this.symbol,
    required this.name,
    required this.quantity,
    required this.price,
    required this.tradeType,
    required this.tradeDate,
    this.realizedPL = 0,
    this.commission = 0,
    this.rawCurrency,
    this.usdRateAtTrade,
    this.brokerConid,
  });
}

/// Thin application boundary around profile-scoped rows in the unified store.
///
/// The UI keeps using the existing [Trade] value type while persistence is
/// scoped by stable profile id. Market candles intentionally do not live here.
class ProfileDataRepository {
  final Database database;

  const ProfileDataRepository(this.database);

  Future<String> profileIdForName(String accountName) async {
    final profile = await database.readProfileByName(accountName);
    if (profile == null) {
      throw StateError('Unknown Market Monk profile: $accountName');
    }
    return profile.id;
  }

  Future<List<Trade>> readTrades(String profileId) async =>
      (await database.readTrades(profileId)).map(_toTrade).toList();

  Future<List<Trade>> readTradesForAccount(String accountName) async =>
      readTrades(await profileIdForName(accountName));

  Stream<List<Trade>> watchTradesForAccount(String accountName) async* {
    final profileId = await profileIdForName(accountName);
    yield* watchTrades(profileId);
  }

  Stream<List<Trade>> watchTrades(String profileId) =>
      database.watchTrades(profileId).map(
            (rows) => rows.map(_toTrade).toList(),
          );

  Future<int> addTrade(String profileId, ProfileTradeWrite trade) =>
      database.addTrade(
        profileId: profileId,
        symbol: trade.symbol,
        name: trade.name,
        quantity: trade.quantity,
        price: trade.price,
        tradeType: trade.tradeType,
        tradeDate: trade.tradeDate,
        realizedPL: trade.realizedPL,
        commission: trade.commission,
        rawCurrency: trade.rawCurrency,
        usdRateAtTrade: trade.usdRateAtTrade,
        brokerConid: trade.brokerConid,
      );

  Future<int> addTrades(
    String profileId,
    Iterable<ProfileTradeWrite> trades,
  ) {
    return database.transaction(() async {
      var inserted = 0;
      for (final trade in trades) {
        await addTrade(profileId, trade);
        inserted++;
      }
      return inserted;
    });
  }

  Future<int> deleteTrade(String profileId, int tradeId) =>
      database.deleteTrade(profileId, tradeId);

  Future<int> deleteTrades(String profileId, Iterable<int> tradeIds) =>
      database.deleteTrades(profileId, tradeIds);

  Future<int> deleteTradesForSymbols(
    String profileId,
    Iterable<String> symbols,
  ) =>
      database.deleteTradesForSymbols(profileId, symbols);

  Future<int> clearTrades(String profileId) => database.clearTrades(profileId);

  Future<int> updateTrade({
    required String profileId,
    required int tradeId,
    double? quantity,
    double? price,
    String? tradeType,
    DateTime? tradeDate,
    double? realizedPL,
    double? commission,
    String? rawCurrency,
    double? usdRateAtTrade,
    bool resetCurrencyMetadata = false,
  }) =>
      database.updateTrade(
        profileId: profileId,
        tradeId: tradeId,
        quantity: quantity,
        price: price,
        tradeType: tradeType,
        tradeDate: tradeDate,
        realizedPL: realizedPL,
        commission: commission,
        rawCurrency: switch (true) {
          _ when resetCurrencyMetadata => const Value(null),
          _ when rawCurrency == null => const Value.absent(),
          _ => Value(rawCurrency),
        },
        usdRateAtTrade: switch (true) {
          _ when resetCurrencyMetadata => const Value(null),
          _ when usdRateAtTrade == null => const Value.absent(),
          _ => Value(usdRateAtTrade),
        },
      );
}

Trade _toTrade(StoredTrade row) => Trade(
      id: row.id,
      symbol: row.symbol,
      name: row.name,
      quantity: row.quantity,
      price: row.price,
      tradeType: row.tradeType,
      tradeDate: row.tradeDate,
      realizedPL: row.realizedPL,
      commission: row.commission,
      rawCurrency: row.rawCurrency,
      usdRateAtTrade: row.usdRateAtTrade,
      brokerConid: row.brokerConid,
    );
