import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/whats_new.dart';

void main() {
  test(
    'release history covers tagged versions',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final releases = jsonDecode(
        await rootBundle.loadString('assets/release_history.json'),
      ) as List<dynamic>;
      expect(releases.length, greaterThanOrEqualTo(114));
      expect((releases.last as Map<String, dynamic>)['version'], '1.0.2+3');
      final versions = releases
          .cast<Map<String, dynamic>>()
          .map((release) => release['version'])
          .toSet();
      for (final version in [
        '1.0.14',
        '1.0.21',
        '1.0.22',
        '1.0.23',
        '1.0.24',
        '1.0.25',
      ]) {
        expect(versions, contains(version));
      }
      final currentVersion = RegExp(r'^version:\s*([^+\s]+)', multiLine: true)
          .firstMatch(File('pubspec.yaml').readAsStringSync())!
          .group(1);
      expect(
        (releases.first as Map<String, dynamic>)['version'],
        currentVersion,
      );
      for (final release in releases.cast<Map<String, dynamic>>()) {
        expect(release['sourceUrl'], startsWith('https://github.com/'));
        expect(release['changes'], isA<List<dynamic>>());
      }
    },
  );

  testWidgets("What's New loads more releases at the bottom", (tester) async {
    await tester.pumpWidget(const MaterialApp(home: WhatsNew()));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text("What's New"), findsOneWidget);
    final releases = jsonDecode(
      File('assets/release_history.json').readAsStringSync(),
    ) as List<dynamic>;
    final count = releases.length;
    expect(
      find.text((releases.first as Map<String, dynamic>)['version'] as String),
      findsOneWidget,
    );
    expect(find.text('Unable to load release notes.'), findsNothing);

    final scrollable = find.byType(Scrollable).last;
    await tester.scrollUntilVisible(
      find.byKey(const Key('load-more-releases')),
      300,
      scrollable: scrollable,
    );
    await tester.ensureVisible(find.byKey(const Key('load-more-releases')));
    await tester.pumpAndSettle();
    expect(find.text('Showing 10 of $count releases'), findsOneWidget);

    final before = tester.state<ScrollableState>(scrollable).position.pixels;
    await tester.tap(find.byKey(const Key('load-more-releases')));
    await tester.pumpAndSettle();

    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      closeTo(before, 1),
    );
    await tester.scrollUntilVisible(
      find.byKey(const Key('load-more-releases')),
      300,
      scrollable: scrollable,
    );
    await tester.ensureVisible(find.byKey(const Key('load-more-releases')));
    await tester.pumpAndSettle();
    expect(find.text('Showing 20 of $count releases'), findsOneWidget);
  });
}
