import 'dart:convert';

import 'package:market_monk/portfolio_period_performance.dart';
import 'package:market_monk/sqlite_settings.dart';

/// Source-backed end-of-day NAV and signed account cash movements.
/// USD and NZD are stored independently at their actual historical rates.
class HistoricalValuation {
  final DateTime date;
  final double usd;
  final double nzd;
  final double flowUsd;
  final double flowNzd;
  const HistoricalValuation(
    this.date,
    this.usd,
    this.nzd,
    this.flowUsd,
    this.flowNzd,
  );

  factory HistoricalValuation.fromRow(List<dynamic> row) {
    if (row.length != 5) throw const FormatException('Invalid valuation row');
    final date = DateTime.parse(row[0] as String);
    final values = row.skip(1).map((v) => (v as num).toDouble()).toList();
    if (values.any((v) => !v.isFinite)) {
      throw const FormatException('Non-finite historical valuation');
    }
    return HistoricalValuation(
      date,
      values[0],
      values[1],
      values[2],
      values[3],
    );
  }

  double value(String code) => code == 'NZD' ? nzd : usd;
  double flow(String code) => code == 'NZD' ? flowNzd : flowUsd;
}

class HistoricalAccountValuations {
  final bool closed;
  final List<HistoricalValuation> points;
  final double liveOffsetUsd;

  /// Settlement date, separate from the ledger's as-of date.
  final DateTime? exitDate;
  const HistoricalAccountValuations(
    this.closed,
    this.points, {
    this.liveOffsetUsd = 0,
    this.exitDate,
  });

  /// Older books carry closed portfolios forward to the book's as-of date.
  /// A final withdrawal on an explicitly closed account is the settlement
  /// boundary, not a zero balance or an arbitrary flat-price observation.
  DateTime? get effectiveExitDate {
    if (!closed || points.isEmpty) return null;
    if (exitDate != null) return exitDate;
    for (final point in points.reversed) {
      if (point.flowUsd == 0 && point.flowNzd == 0) continue;
      if (point.flowUsd <= 0 && point.flowNzd <= 0) return point.date;
      break;
    }
    return points.last.date;
  }

  HistoricalValuation? valuationAt(DateTime date) {
    HistoricalValuation? found;
    for (final point in points) {
      if (point.date.isAfter(date)) break;
      found = point;
    }
    if (found == null) return null;
    if (!closed && date.difference(found.date).inDays > 7) return null;
    return found;
  }

  List<HistoricalValuation> get lifetimePoints {
    final end = effectiveExitDate;
    return end == null
        ? points
        : points.takeWhile((point) => !point.date.isAfter(end)).toList();
  }

  bool overlaps(DateTime start, DateTime? end) =>
      points.isNotEmpty &&
      (effectiveExitDate == null || !effectiveExitDate!.isBefore(start)) &&
      (end == null || !points.first.date.isAfter(end));
}

class HistoricalValuationBook {
  static const storageKey = 'historicalValuationBookV1';
  static String? _cachedJson;
  static HistoricalValuationBook? _cached;
  final DateTime asOf;

  /// Persisted and queried exclusively by immutable database profile ID.
  final Map<String, HistoricalAccountValuations> accounts;
  final Map<String, String> sourceNames;
  final Map<String, HistoricalAccountValuations> unboundAccounts;
  final List<HistoricalValuation> combined;
  final List<List<String>> exchangeTransactions;

  int get accountCount => accounts.length + unboundAccounts.length;
  int get transactionCount => exchangeTransactions.length;

  HistoricalAccountValuations? accountFor(String? profileId) =>
      accounts[profileId];

  HistoricalValuationBook({
    required this.asOf,
    required this.accounts,
    required this.sourceNames,
    required this.unboundAccounts,
    required this.combined,
    required this.exchangeTransactions,
  });

  static List<HistoricalValuation> _points(dynamic value) {
    final result = (value as List)
        .map((row) => HistoricalValuation.fromRow(row as List))
        .toList();
    if (result.isEmpty) throw const FormatException('Empty valuation history');
    for (var i = 1; i < result.length; i++) {
      if (!result[i].date.isAfter(result[i - 1].date)) {
        throw const FormatException(
          'Valuation dates must be unique and ordered',
        );
      }
    }
    return result;
  }

  factory HistoricalValuationBook.parse(String raw) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['version'] != 2) {
      throw const FormatException('Unsupported stored valuation history');
    }
    final asOf = DateTime.parse(data['asOf'] as String);
    Map<String, HistoricalAccountValuations> readAccounts(dynamic value) {
      final result = <String, HistoricalAccountValuations>{};
      for (final entry in (value as Map<String, dynamic>).entries) {
        final item = entry.value as Map<String, dynamic>;
        final points = _points(item['points']);
        if (points.last.date.isAfter(asOf)) {
          throw const FormatException('Future valuation date');
        }
        final exit = item['exitDate'] == null
            ? null
            : DateTime.parse(item['exitDate'] as String);
        if (exit != null &&
            (item['closed'] != true ||
                !points.any((point) => point.date == exit))) {
          throw const FormatException('Invalid portfolio exit date');
        }
        result[entry.key] = HistoricalAccountValuations(
          item['closed'] == true,
          points,
          liveOffsetUsd: (item['liveOffsetUsd'] as num?)?.toDouble() ?? 0,
          exitDate: exit,
        );
      }
      return Map.unmodifiable(result);
    }

    final accounts = readAccounts(data['accounts']);
    final unbound =
        readAccounts(data['unboundAccounts'] ?? <String, dynamic>{});
    final combined = _points(data['combined']);
    if ((accounts.isEmpty && unbound.isEmpty) || combined.last.date != asOf) {
      throw const FormatException('Invalid combined history');
    }
    return HistoricalValuationBook(
      asOf: asOf,
      accounts: accounts,
      sourceNames: Map.unmodifiable(
        (data['sourceNames'] as Map<String, dynamic>? ?? {})
            .cast<String, String>(),
      ),
      unboundAccounts: unbound,
      combined: combined,
      exchangeTransactions: [
        for (final row in (data['binanceTransactions'] as List? ?? const []))
          (row as List).cast<String>(),
      ],
    );
  }

  static HistoricalValuationBook? get loaded {
    final raw = SqliteSettings.loaded?.getString(storageKey);
    if (raw == null) return null;
    if (raw == _cachedJson) return _cached;
    final result = HistoricalValuationBook.parse(raw);
    _cachedJson = raw;
    _cached = result;
    return result;
  }

  /// Upgrade once at the storage/import boundary. Unknown legacy names are
  /// retained separately, never guessed or attached to a newly created profile.
  static String upgrade(
    String raw,
    Map<String, String> profiles, {
    Map<String, String> previousSourceNames = const {},
  }) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    if (data['version'] == 2) return raw;
    if (data['version'] != 1) {
      throw const FormatException('Unsupported valuation history');
    }
    final legacy = data['accounts'] as Map<String, dynamic>;
    final explicitIds = (data['profileIds'] as Map<String, dynamic>? ?? {})
        .cast<String, String>();
    final accounts = <String, dynamic>{};
    final names = <String, String>{};
    final unbound = <String, dynamic>{};
    for (final entry in legacy.entries) {
      final name = entry.key;
      final id =
          explicitIds[name] ?? previousSourceNames[name] ?? profiles[name];
      if (id == null) {
        unbound[name] = entry.value;
        continue;
      }
      if (accounts.containsKey(id)) {
        throw FormatException('Multiple valuation histories for profile $id');
      }
      accounts[id] = entry.value;
      names[id] = name;
    }
    data
      ..['version'] = 2
      ..['accounts'] = accounts
      ..['sourceNames'] = names
      ..['unboundAccounts'] = unbound
      ..remove('profileIds');
    return jsonEncode(data);
  }

  static Future<void> migrateStoredProfiles(
    SqliteSettings settings,
    Map<String, String> profiles,
  ) async {
    final raw = settings.getString(storageKey);
    if (raw == null) return;
    final updated = upgrade(raw, profiles);
    if (updated != raw) {
      HistoricalValuationBook.parse(updated);
      await settings.setString(storageKey, updated);
    }
  }

  static Future<HistoricalValuationBook> import(String raw) async {
    final settings = await SqliteSettings.getInstance();
    final profiles = {
      for (final profile in await settings.database.readProfiles())
        profile.name: profile.id,
    };
    await migrateStoredProfiles(settings, profiles);
    final previous = loaded;
    raw = upgrade(
      raw,
      profiles,
      previousSourceNames: {
        for (final entry in previous?.sourceNames.entries ??
            const <MapEntry<String, String>>[])
          entry.value: entry.key,
      },
    );
    final book = HistoricalValuationBook.parse(raw);
    if (book.unboundAccounts.isNotEmpty ||
        book.accounts.keys.any((id) => !profiles.containsValue(id))) {
      throw const FormatException(
          'Valuation history contains accounts without matching profile IDs. '
          'Map them to existing profiles before importing.');
    }
    await settings.setString(storageKey, raw);
    _cachedJson = raw;
    _cached = book;
    return book;
  }
}

/// Gross contributed capital is stable after withdrawals. Realised gains
/// remain in the return after cash is transferred out of a closed account.
typedef HistoricalReturn = ({
  DateTime date,
  double value,
  double gain,
  double basis
});

List<HistoricalReturn> historicalReturns(
  List<HistoricalValuation> points,
  String currency, {
  DateTime? start,
  DateTime? end,
  bool grossCapital = true,
}) {
  if (points.isEmpty) return [];
  final startDay = start ?? points.first.date;
  final endDay = end ?? points.last.date;
  var baseline = 0.0;
  var begin = 0;
  while (begin < points.length && points[begin].date.isBefore(startDay)) {
    baseline = points[begin].value(currency);
    begin++;
  }
  var basis = baseline;
  var net = 0.0;
  final result = <HistoricalReturn>[];
  if (begin > 0 && begin < points.length) {
    result.add(
      (date: points[begin - 1].date, value: baseline, gain: 0, basis: basis),
    );
  }
  for (final point in points.skip(begin)) {
    if (point.date.isAfter(endDay)) break;
    final flow = point.flow(currency);
    net += flow;
    if (!grossCapital || flow > 0) basis += flow;
    final value = point.value(currency);
    result.add(
      (
        date: point.date,
        value: value,
        gain: value - baseline - net,
        basis: basis
      ),
    );
  }
  return result;
}

PortfolioPeriodPerformance? historicalPerformance(
  List<HistoricalValuation> points,
  String currency,
  double spot, {
  DateTime? start,
  DateTime? end,
  bool grossCapital = true,
}) {
  if (!spot.isFinite || spot <= 0) return null;
  final returns = historicalReturns(
    points,
    currency,
    start: start,
    end: end,
    grossCapital: grossCapital,
  );
  if (returns.isEmpty || returns.last.basis <= 0) return null;
  final last = returns.last;
  return PortfolioPeriodPerformance(last.gain / spot, last.basis / spot);
}

double historicalCashOut(List<HistoricalValuation> points, String currency) {
  if (points.isEmpty) return 0;
  return points.last.value(currency) -
      points
          .where((p) => p.flow(currency) < 0)
          .fold<double>(0, (sum, p) => sum + p.flow(currency));
}
