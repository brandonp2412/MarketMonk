import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/historical_valuations.dart';

void main() {
  HistoricalValuation p(int d, double v, double f) =>
      HistoricalValuation(DateTime(2024, 1, d), v, v, f, f);
  test('closed lifecycle ends at last withdrawal without altering ledger', () {
    final points = [
      p(1, 100, 100),
      p(2, 150, 0),
      p(3, 0, -150),
      p(4, 2, 0),
      p(5, 3, 0),
    ];
    final account = HistoricalAccountValuations(true, points);
    expect(account.effectiveExitDate, DateTime(2024, 1, 3));
    expect(account.lifetimePoints, points.take(3).toList());
    expect(account.points, same(points));
    expect(account.overlaps(DateTime(2024, 1, 3), null), isTrue);
    expect(account.overlaps(DateTime(2024, 1, 4), null), isFalse);
    expect(
      account.overlaps(DateTime(2023, 12, 1), DateTime(2023, 12, 31)),
      isFalse,
    );
    expect(
      historicalPerformance(account.lifetimePoints, 'NZD', 1)!.percent,
      50,
    );
    final live = HistoricalAccountValuations(false, points);
    expect(live.effectiveExitDate, isNull);
    expect(live.lifetimePoints, same(points));
    expect(live.overlaps(DateTime(2024, 1, 4), null), isTrue);
  });

  test('explicit closure takes priority over inferred settlement', () {
    final account = HistoricalAccountValuations(
      true,
      [p(1, 100, 100), p(2, 150, 0), p(3, 0, -150), p(4, 0, 0)],
      exitDate: DateTime(2024, 1, 2),
    );
    expect(account.effectiveExitDate, DateTime(2024, 1, 2));
    expect(account.lifetimePoints.length, 2);
  });
  test('legacy migration preserves unmatched history without name fallback',
      () {
    final raw = jsonEncode({
      'version': 1,
      'asOf': '2024-01-01',
      'accounts': {
        'Existing': {
          'points': [
            ['2024-01-01', 100, 100, 100, 100],
          ],
        },
        'Missing': {
          'points': [
            ['2024-01-01', 50, 50, 50, 50],
          ],
        },
      },
      'combined': [
        ['2024-01-01', 150, 150, 150, 150],
      ],
    });
    final migrated = HistoricalValuationBook.upgrade(raw, {'Existing': 'id-a'});
    final book = HistoricalValuationBook.parse(migrated);
    expect(book.accountFor('id-a')!.points.single.usd, 100);
    expect(book.unboundAccounts['Missing']!.points.single.usd, 50);
    expect(book.accountCount, 2);
    expect(book.accountFor('Missing'), isNull);
    expect(book.combined.single.usd, 150);
    expect(
      HistoricalValuationBook.upgrade(migrated, {'Missing': 'id-b'}),
      migrated,
    );
    expect(book.accountFor('id-b'), isNull);
  });

  test('legacy migration rejects duplicate identity mappings', () {
    final raw = jsonEncode({
      'version': 1,
      'asOf': '2024-01-01',
      'accounts': {'A': {}, 'B': {}},
      'profileIds': {'A': 'same', 'B': 'same'},
    });
    expect(
      () => HistoricalValuationBook.upgrade(raw, {}),
      throwsFormatException,
    );
  });
  test(
      'closed account keeps profit and stable return after withdrawing all cash',
      () {
    final points = [p(1, 100, 100), p(2, 150, 0), p(3, 0, -150)];
    final timeline = historicalReturns(points, 'NZD');
    expect(timeline.last.gain, 50);
    expect(timeline.last.basis, 100);
    expect(historicalPerformance(points, 'NZD', 1)!.percent, 50);
    expect(historicalCashOut(points, 'NZD'), 150);
  });
  test('period begins from preceding actual NAV', () {
    final points = [p(1, 100, 100), p(2, 130, 20), p(3, 100, -50)];
    final result =
        historicalPerformance(points, 'NZD', 1, start: DateTime(2024, 1, 2))!;
    expect(result.gain, 30);
    expect(result.basis, 120);
    expect(result.percent, 25);
  });
  test('transfer bridge preserves combined value and zero external flow', () {
    final points = [p(1, 100, 100), p(2, 100, 0), p(3, 100, 0)];
    expect(historicalPerformance(points, 'NZD', 1)!.percent, 0);
  });
}
