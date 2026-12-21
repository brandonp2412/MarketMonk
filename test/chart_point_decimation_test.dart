import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/market_line_chart.dart';

void main() {
  test('sparse points are drawn unchanged', () {
    final points = [for (var i = 0; i < 50; i++) Offset(i * 4.0, i * 1.0)];
    expect(decimateChartPoints(points), same(points));
  });

  test('dense points keep each pixel column shape', () {
    final points = [
      for (var i = 0; i < 1000; i++)
        Offset(i / 10, i.isEven ? i.toDouble() : -i.toDouble()),
    ];
    final kept = decimateChartPoints(points);

    expect(kept.length, lessThanOrEqualTo(400));
    expect(kept.first, points.first);
    expect(kept.last, points.last);
    for (var column = 0; column < 100; column++) {
      final source = points.where((point) => point.dx.floor() == column);
      final drawn = kept.where((point) => point.dx.floor() == column);
      expect(
        drawn.map((point) => point.dy).reduce((a, b) => a < b ? a : b),
        source.map((point) => point.dy).reduce((a, b) => a < b ? a : b),
      );
      expect(
        drawn.map((point) => point.dy).reduce((a, b) => a > b ? a : b),
        source.map((point) => point.dy).reduce((a, b) => a > b ? a : b),
      );
    }
    for (var i = 1; i < kept.length; i++) {
      expect(kept[i].dx, greaterThanOrEqualTo(kept[i - 1].dx));
    }
  });
}
