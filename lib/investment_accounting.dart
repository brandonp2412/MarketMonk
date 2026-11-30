import 'dart:convert';

import 'package:csv/csv.dart';
import 'package:market_monk/sqlite_settings.dart';

enum AccountingKind {
  contribution,
  withdrawal,
  transfer,
  mixedFunding,
  income,
  fee,
  unclassified,
}

class AccountingEntry {
  final String date;
  final String account;
  final int minorAmount;
  final String currency;
  final AccountingKind kind;
  final String transferGroup;
  final String source;
  final String note;

  const AccountingEntry({
    required this.date,
    required this.account,
    required this.minorAmount,
    required this.currency,
    required this.kind,
    required this.transferGroup,
    required this.source,
    required this.note,
  });

  static const header = [
    'date',
    'account',
    'amount',
    'currency',
    'classification',
    'transfer_group',
    'source',
    'note',
  ];

  static AccountingEntry fromRow(List<String> row) {
    if (row.length != header.length) {
      throw const FormatException('Invalid accounting row');
    }
    final date = DateTime.tryParse(row[0]);
    if (date == null ||
        date.toIso8601String().substring(0, 10) != row[0] ||
        row[1].trim().isEmpty ||
        !RegExp(r'^[A-Z]{3}$').hasMatch(row[3]) ||
        row[6].trim().isEmpty) {
      throw const FormatException(
        'Invalid accounting date, account, currency or source',
      );
    }
    final amount = double.tryParse(row[2]);
    if (amount == null ||
        !amount.isFinite ||
        amount == 0 ||
        amount.abs() > 1e12 ||
        (amount * 100 - (amount * 100).round()).abs() > 1e-3) {
      throw const FormatException('Invalid accounting amount');
    }
    final kind = switch (row[4]) {
      'external funding' || 'contribution' => AccountingKind.contribution,
      'external withdrawal' => AccountingKind.withdrawal,
      'matched internal transfer' || 'transfer' => AccountingKind.transfer,
      'broker funding' => AccountingKind.mixedFunding,
      'income' => AccountingKind.income,
      'fee' => AccountingKind.fee,
      'withdrawal' ||
      'unclassified' ||
      'unclassified broker cash flow' =>
        AccountingKind.unclassified,
      'sale proceeds moved to bank' ||
      'broker migration out' ||
      'migration funding' ||
      'bank transfer in' =>
        AccountingKind.transfer,
      'mixedFunding' => AccountingKind.mixedFunding,
      _ =>
        throw FormatException('Unknown accounting classification: ${row[4]}'),
    };
    if ((kind == AccountingKind.contribution && amount < 0) ||
        (kind == AccountingKind.withdrawal && amount > 0) ||
        (kind == AccountingKind.transfer && row[5].isEmpty)) {
      throw const FormatException(
        'Invalid accounting classification or transfer group',
      );
    }
    return AccountingEntry(
      date: row[0],
      account: row[1],
      minorAmount: (amount * 100).round(),
      currency: row[3],
      kind: kind,
      transferGroup: row[5],
      source: row[6],
      note: row[7],
    );
  }

  List<String> get row => [
        date,
        account,
        (minorAmount / 100).toStringAsFixed(2),
        currency,
        kind == AccountingKind.withdrawal ? 'external withdrawal' : kind.name,
        transferGroup,
        source,
        note,
      ];

  String get identity => jsonEncode(
        [date, account, minorAmount, currency, transferGroup, source, note],
      );

  AccountingEntry withKind(AccountingKind value, String group) =>
      AccountingEntry.fromRow([
        ...row.take(4),
        value == AccountingKind.withdrawal ? 'external withdrawal' : value.name,
        group,
        ...row.skip(6),
      ]);
}

class InvestmentAccounting {
  final List<AccountingEntry> entries;
  const InvestmentAccounting(this.entries);
  static const storageKey = 'investmentAccountingV1';

  static InvestmentAccounting parseCsv(String contents) {
    final rows = Csv().decode(contents.replaceFirst('\uFEFF', ''));
    if (rows.isEmpty ||
        jsonEncode(rows.first.map((v) => v.toString()).toList()) !=
            jsonEncode(AccountingEntry.header)) {
      throw const FormatException(
        'Expected accounting CSV with date, account, amount, currency, classification, transfer_group, source, note',
      );
    }
    return InvestmentAccounting([
      for (final row in rows.skip(1))
        if (row.any((v) => v.toString().isNotEmpty))
          AccountingEntry.fromRow(row.map((v) => v.toString()).toList()),
    ]).merged(const InvestmentAccounting([]));
  }

  static Future<InvestmentAccounting> load() async {
    return fromSettings(await SqliteSettings.getInstance());
  }

  static InvestmentAccounting fromSettings(SqliteSettings? settings) {
    final json = settings?.getString(storageKey);
    if (json == null) return const InvestmentAccounting([]);
    final decoded = jsonDecode(json) as List;
    return InvestmentAccounting([
      for (final row in decoded)
        AccountingEntry.fromRow((row as List).cast<String>()),
    ]);
  }

  Future<void> save() async {
    final settings = await SqliteSettings.getInstance();
    await settings.setString(
      storageKey,
      jsonEncode(entries.map((e) => e.row).toList()),
    );
  }

  InvestmentAccounting merged(InvestmentAccounting incoming) {
    final result = {for (final e in entries) e.identity: e};
    for (final e in incoming.entries) {
      result.putIfAbsent(e.identity, () => e);
    }
    return InvestmentAccounting(
      result.values.toList()..sort((a, b) => a.date.compareTo(b.date)),
    );
  }

  Map<String, int> totals(bool Function(AccountingEntry) predicate) {
    final result = <String, int>{};
    for (final entry in entries.where(predicate)) {
      result.update(
        entry.currency,
        (v) => v + entry.minorAmount,
        ifAbsent: () => entry.minorAmount,
      );
    }
    return result;
  }

  Map<String, Map<String, int>> get transferBalances {
    final result = <String, Map<String, int>>{};
    for (final entry in entries.where((e) => e.transferGroup.isNotEmpty)) {
      final balances = result.putIfAbsent(entry.transferGroup, () => {});
      balances.update(
        entry.currency,
        (v) => v + entry.minorAmount,
        ifAbsent: () => entry.minorAmount,
      );
    }
    return result;
  }

  List<AccountingEntry> get unresolved => [
        for (final e in entries)
          if (e.kind == AccountingKind.unclassified ||
              e.kind == AccountingKind.mixedFunding)
            e,
      ];

  bool get hasUnresolvedTransfers => transferBalances.values
      .any((balances) => balances.values.any((amount) => amount != 0));

  static bool get hasImportedLedger =>
      SqliteSettings.loaded?.getString(storageKey) != null;

  static bool get combinedAccountingIncomplete {
    try {
      final ledger = fromSettings(SqliteSettings.loaded);
      return ledger.entries.isNotEmpty && !ledger.canCalculateLifetimeReturn;
    } on FormatException {
      return true;
    }
  }

  bool get canCalculateLifetimeReturn =>
      entries.isNotEmpty &&
      unresolved.isEmpty &&
      !hasUnresolvedTransfers &&
      entries.any((e) => e.kind == AccountingKind.contribution);

  // The caller must supply the complete portfolio NAV and historical FX.
  // Never use today's rate for past external flows.
  double? lifetimeGain({
    required double currentValue,
    required double? Function(String currency, String date) rate,
    required bool completeHistory,
  }) {
    if (!completeHistory ||
        !canCalculateLifetimeReturn ||
        !currentValue.isFinite ||
        currentValue < 0) return null;
    var basis = 0.0;
    for (final e in entries) {
      if (e.kind != AccountingKind.contribution &&
          e.kind != AccountingKind.withdrawal) continue;
      final fx = rate(e.currency, e.date);
      if (fx == null || !fx.isFinite || fx <= 0) return null;
      basis += e.minorAmount / 100 * fx;
    }
    return currentValue - basis;
  }
}
