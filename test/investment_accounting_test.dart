import 'package:flutter_test/flutter_test.dart';
import 'sqlite_test_support.dart';
import 'package:market_monk/investment_accounting.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const header =
      'date,account,amount,currency,classification,transfer_group,source,note\n';
  test('cash contributions are distinct from matched transfers and fees', () {
    final ledger = InvestmentAccounting.parseCsv(
      '${header}2024-01-01,A,100,NZD,external funding,,bank,deposit\n2024-01-02,A,-70,NZD,transfer,T1,bank,withdrawal\n2024-01-03,B,70,NZD,transfer,T1,bank,deposit\n2024-01-04,B,-1,NZD,fee,,broker,fee\n2024-01-05,B,-10,NZD,external withdrawal,,bank,withdrawal\n',
    );
    expect(
      ledger.totals((e) => e.kind == AccountingKind.contribution),
      {'NZD': 10000},
    );
    expect(ledger.transferBalances['T1'], {'NZD': 0});
    expect(ledger.canCalculateLifetimeReturn, isTrue);
    expect(
      ledger.lifetimeGain(
        currentValue: 120,
        rate: (_, __) => 1,
        completeHistory: true,
      ),
      30,
    );
    expect(
      ledger.lifetimeGain(
        currentValue: 120,
        rate: (_, __) => 1,
        completeHistory: false,
      ),
      isNull,
    );
    expect(
      ledger.lifetimeGain(
        currentValue: 120,
        rate: (_, __) => null,
        completeHistory: true,
      ),
      isNull,
    );
    expect(ledger.merged(ledger).entries.length, 5);
  });
  test('unmatched and mixed transfers block lifetime gain', () {
    final ledger = InvestmentAccounting.parseCsv(
      '${header}2024-01-01,A,100,NZD,broker funding,T1,bank,mixed\n2024-01-02,B,-70,NZD,transfer,T1,bank,sale\n',
    );
    expect(ledger.transferBalances['T1'], {'NZD': 3000});
    expect(ledger.unresolved.length, 1);
    expect(ledger.canCalculateLifetimeReturn, isFalse);
    expect(
      ledger.lifetimeGain(
        currentValue: 120,
        rate: (_, __) => 1,
        completeHistory: true,
      ),
      isNull,
    );
  });
  test('invalid imports fail atomically', () {
    expect(
      () => InvestmentAccounting.parseCsv(
        '${header}2024-02-31,A,100,NZD,external funding,,bank,deposit\n',
      ),
      throwsFormatException,
    );
    expect(
      () => InvestmentAccounting.parseCsv(
        '${header}2024-01-01,A,100,NZD,transfer,,bank,deposit\n',
      ),
      throwsFormatException,
    );
  });
  test('accounting is persisted through a fresh SQLite settings load',
      () async {
    await seedTestSqlite({});
    final ledger = InvestmentAccounting.parseCsv(
      '${header}2024-01-01,A,100,NZD,external funding,,bank,deposit\n',
    );
    await ledger.save();
    await SqliteSettings.useInstance(SqliteSettings.load(testDatabase));
    final restored = await InvestmentAccounting.load();
    expect(restored.entries.single.minorAmount, 10000);
    expect(restored.merged(ledger).entries.length, 1);
    expect(InvestmentAccounting.hasImportedLedger, isTrue);
    expect(InvestmentAccounting.combinedAccountingIncomplete, isFalse);
    final unresolved = InvestmentAccounting.parseCsv(
      '${header}2024-01-02,A,-20,NZD,unclassified,,bank,unknown\n',
    );
    await restored.merged(unresolved).save();
    expect(InvestmentAccounting.combinedAccountingIncomplete, isTrue);
  });
}
