import 'package:drift/drift.dart';
import 'package:market_monk/database.dart';
import 'package:market_monk/exchange_rate_service.dart';
import 'package:market_monk/portfolio_period_performance.dart';
import 'package:market_monk/portfolio_allocation.dart';
import 'package:market_monk/profile_data_repository.dart';
import 'package:market_monk/temporal_currency_returns.dart';
import 'package:market_monk/utils.dart';

int cashDay(DateTime date) => date.year * 10000 + date.month * 100 + date.day;

DateTime cashDate(int day) =>
    DateTime(day ~/ 10000, day ~/ 100 % 100, day % 100);

class CashHolding {
  final ManualCashHolding details;
  final List<ManualCashAdjustment> adjustments;

  const CashHolding(this.details, this.adjustments);

  String get name => details.label ?? 'Manual cash';
  String get currency => details.currency;

  double balanceAt(DateTime date) => adjustments
      .where((entry) => entry.day <= cashDay(date))
      .fold(0, (balance, entry) => balance + entry.amount);
}

class CashRepository {
  final Database database;
  const CashRepository(this.database);

  Future<List<CashHolding>> readAccount(String name) async {
    final profile = await database.readProfileByName(name);
    return profile == null ? [] : read(profile.id);
  }

  Future<List<CashHolding>> read(String profileId) async {
    final query = database.select(database.manualCashHoldings).join([
      leftOuterJoin(
        database.manualCashAdjustments,
        database.manualCashAdjustments.holdingId
            .equalsExp(database.manualCashHoldings.id),
      ),
    ])
      ..where(database.manualCashHoldings.profileId.equals(profileId))
      ..orderBy([
        OrderingTerm.asc(database.manualCashHoldings.id),
        OrderingTerm.asc(database.manualCashAdjustments.day),
        OrderingTerm.asc(database.manualCashAdjustments.id),
      ]);
    final holdings = <int, CashHolding>{};
    for (final row in await query.get()) {
      final details = row.readTable(database.manualCashHoldings);
      final holding = holdings.putIfAbsent(
        details.id,
        () => CashHolding(details, []),
      );
      final adjustment = row.readTableOrNull(database.manualCashAdjustments);
      if (adjustment != null) holding.adjustments.add(adjustment);
    }
    return holdings.values.toList();
  }

  Future<void> save({
    required String profileId,
    int? holdingId,
    required String currency,
    required String label,
    required double? interestRate,
    required DateTime date,
    required double amount,
    required bool isInterest,
  }) async {
    currency = currency.trim().toUpperCase();
    label = label.trim();
    final day = cashDay(date);
    if (!RegExp(r'^[A-Z]{3}$').hasMatch(currency) ||
        label.length > 120 ||
        !amount.isFinite ||
        (isInterest && amount <= 0) ||
        (holdingId == null && (isInterest || amount <= 0)) ||
        (interestRate != null &&
            (!interestRate.isFinite || interestRate < 0)) ||
        day > cashDay(DateTime.now())) {
      throw const FormatException('Enter valid cash holding details');
    }
    final name = label.isEmpty ? null : label;
    await database.transaction(() async {
      final int id;
      if (holdingId == null) {
        id = await database.into(database.manualCashHoldings).insert(
              ManualCashHoldingsCompanion.insert(
                profileId: profileId,
                currency: currency,
                label: Value(name),
                interestRate: Value(interestRate),
              ),
            );
      } else {
        final holding = (await read(profileId))
            .where((item) => item.details.id == holdingId)
            .firstOrNull;
        if (holding == null || holding.currency != currency) {
          throw StateError('Cash holding is unavailable');
        }
        var balance = 0.0;
        final changes = [
          ...holding.adjustments,
          ManualCashAdjustment(
            id: 0,
            holdingId: holdingId,
            day: day,
            amount: amount,
            isInterest: isInterest,
          ),
        ]..sort((a, b) => a.day.compareTo(b.day));
        for (var index = 0; index < changes.length; index++) {
          final entry = changes[index];
          balance += entry.amount;
          final continues =
              index + 1 < changes.length && changes[index + 1].day == entry.day;
          if (!continues && (!balance.isFinite || balance < -1e-8)) {
            throw const FormatException(
              'The adjustment would overdraw this holding',
            );
          }
        }
        await (database.update(database.manualCashHoldings)
              ..where((row) => row.id.equals(holdingId)))
            .write(
          ManualCashHoldingsCompanion(
            label: Value(name),
            interestRate: Value(interestRate),
          ),
        );
        id = holdingId;
      }
      if (amount != 0) {
        await database.into(database.manualCashAdjustments).insert(
              ManualCashAdjustmentsCompanion.insert(
                holdingId: id,
                day: day,
                amount: amount,
                isInterest: isInterest,
              ),
            );
      }
    });
  }
}

CashRepository get cashRepository => CashRepository(profileDataDatabase);

class CashValuation {
  final List<CashHolding> holdings;
  final Map<String, Map<DateTime, double>> rates;
  final DateTime now;

  CashValuation(this.holdings, this.rates, this.now);

  static Future<CashValuation> load(
    List<CashHolding> holdings,
    Iterable<DateTime> dates, {
    DateTime? now,
    Future<double> Function(String, DateTime)? rateLoader,
    Iterable<String> extraCurrencies = const [],
  }) async {
    now ??= DateTime.now();
    final days = {
      ...dates,
      for (final holding in holdings)
        for (final entry in holding.adjustments) cashDate(entry.day),
    };
    final codes = {
      ...holdings.map((holding) => holding.currency),
      ...extraCurrencies,
    };
    await Future.wait(codes.map(ensureCashSpotRate));
    final values = await Future.wait([
      for (final code in codes)
        loadTemporalRatesForDates(
          days.where((date) => cashDay(date) < cashDay(now!)),
          code,
          rateLoader: rateLoader,
        ),
    ]);
    return CashValuation(holdings, Map.fromIterables(codes, values), now);
  }

  DateTime? get inception => cashInception(holdings);

  List<PortfolioAllocation> allocationAt(DateTime date) => [
        for (final holding in holdings)
          if (holdingUsd(holding, date) case final value? when value > 0)
            PortfolioAllocation(
              'cash:${holding.details.id}:${holding.currency}',
              holding.name,
              value,
              isCash: true,
            ),
      ];

  double? rate(String code, DateTime date) {
    final value = switch (true) {
      _ when code == 'USD' => 1.0,
      _ => cashDay(date) >= cashDay(now)
          ? allRatesFromUsd[code]
          : rates[code]?[temporalFxDay(date)]
    };
    return value != null && value.isFinite && value > 0 ? value : null;
  }

  double? holdingUsd(CashHolding holding, DateTime date) {
    final balance = holding.balanceAt(date);
    if (balance.abs() < 1e-8) return 0;
    final fx = rate(holding.currency, date);
    return fx == null ? null : balance / fx;
  }

  double? valueUsd(DateTime date) {
    var sum = 0.0;
    for (final holding in holdings) {
      final value = holdingUsd(holding, date);
      if (value == null) return null;
      sum += value;
    }
    return sum;
  }

  Map<DateTime, double> flowsUsd() {
    final flows = <DateTime, double>{};
    for (final holding in holdings) {
      for (final entry in holding.adjustments) {
        if (entry.isInterest) continue;
        final date = cashDate(entry.day);
        final fx = rate(holding.currency, date);
        final value = fx == null ? double.nan : entry.amount / fx;
        flows.update(date, (sum) => sum + value, ifAbsent: () => value);
      }
    }
    return flows;
  }

  Map<DateTime, double> valuesWithCash(
    Map<DateTime, double> values,
    Iterable<DateTime> dates, {
    required bool cashOnly,
    String displayCurrency = 'USD',
  }) {
    if (holdings.isEmpty) return values;
    final ordered = values.keys.toList()..sort();
    final allDates = {...ordered, ...dates}.toList()..sort();
    final result = <DateTime, double>{};
    var index = -1;
    for (final date in allDates) {
      while (index + 1 < ordered.length && !ordered[index + 1].isAfter(date)) {
        index++;
      }
      if (!cashOnly &&
          (index < 0 || date.difference(ordered[index]).inDays > 7)) continue;
      final cash = valueUsd(date);
      final fx = rate(displayCurrency, date);
      if (cash == null || fx == null) continue;
      if (index < 0 && cashDay(date) < cashDay(inception!)) continue;
      final base = index < 0 ? 0.0 : values[ordered[index]]!;
      result[date] = base + cash * fx;
    }
    return result;
  }

  PortfolioPeriodPerformance? performanceAt(DateTime date, String code) {
    double? convert(double amount, String from, DateTime day) {
      if (amount == 0 || from == code) return amount;
      final sourceRate = rate(from, day);
      final displayRate = rate(code, day);
      return sourceRate == null || displayRate == null
          ? null
          : amount * displayRate / sourceRate;
    }

    var value = 0.0;
    var basis = 0.0;
    final day = cashDay(date);
    for (final holding in holdings) {
      final converted =
          convert(holding.balanceAt(date), holding.currency, date);
      if (converted == null) return null;
      value += converted;
      for (final entry in holding.adjustments) {
        if (entry.isInterest || entry.day > day) continue;
        final flow =
            convert(entry.amount, holding.currency, cashDate(entry.day));
        if (flow == null) return null;
        basis += flow;
      }
    }
    return PortfolioPeriodPerformance(value - basis, basis);
  }
}

Future<void> ensureCashSpotRate(String code) async {
  if (code == 'USD' || allRatesFromUsd.containsKey(code)) return;
  try {
    allRatesFromUsd[code] = (await refreshUsdRate(code)).rate;
  } catch (_) {}
}

String formatManualCash(CashHolding holding, DateTime date) =>
    '${holding.currency} ${holding.balanceAt(date).toStringAsFixed(2)}';

DateTime? cashInception(Iterable<CashHolding> holdings) {
  final days = [
    for (final holding in holdings)
      for (final entry in holding.adjustments) entry.day,
  ]..sort();
  return days.isEmpty ? null : cashDate(days.first);
}

Iterable<DateTime> cashPortfolioDates(
  List<CashHolding> holdings,
  DateTime now,
) sync* {
  final first = cashInception(holdings);
  if (first == null) return;
  for (var weeks = 2; weeks <= 52; weeks += 2) {
    final date = DateTime(now.year, now.month, now.day - weeks * 7);
    if (cashDay(date) < cashDay(first)) break;
    yield date;
  }
}

String cashAllocationSymbol(String symbol) =>
    symbol.startsWith('cash:') ? symbol.split(':').last : symbol;
