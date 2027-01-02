import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/vi_navigation.dart';

void main() {
  tearDown(() {
    ViNavigation.instance.target = null;
    ModalRouteTracker.instance.modalDepth = 0;
  });

  test('viFocusIndex moves focus one step and clamps without wrapping', () {
    // (current, delta, length) -> expected
    const cases = <(String, int, int, int, int)>[
      // An empty list has no focus.
      ('empty, forward', -1, 1, 0, -1),
      ('empty, backward', 0, -1, 0, -1),
      // The first move from no focus lands on an end.
      ('no focus, forward', -1, 1, 3, 0),
      ('no focus, backward', -1, -1, 3, 2),
      // Moves one step at a time.
      ('step forward', 0, 1, 3, 1),
      ('step backward', 2, -1, 3, 1),
      // Clamps at both ends without wrapping.
      ('past the end', 2, 1, 3, 2),
      ('before the start', 0, -1, 3, 0),
      ('big jump forward', 0, 10, 3, 2),
      ('big jump backward', 2, -10, 3, 0),
    ];
    for (final (label, current, delta, length, expected) in cases) {
      expect(viFocusIndex(current, delta, length), expected, reason: label);
    }
  });

  testWidgets('ModalRouteTracker counts dialog and page pushes and pops', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: [ModalRouteTracker.instance],
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => const AlertDialog(
                      content: Text('dialog'),
                    ),
                  ),
                  child: const Text('open dialog'),
                ),
                TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const Scaffold(body: Text('page')),
                    ),
                  ),
                  child: const Text('open page'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(ModalRouteTracker.instance.modalDepth, 0);

    for (final (button, content) in [
      ('open dialog', 'dialog'),
      ('open page', 'page'),
    ]) {
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(ModalRouteTracker.instance.modalDepth, 1, reason: button);

      Navigator.pop(tester.element(find.text(content)));
      await tester.pumpAndSettle();
      expect(ModalRouteTracker.instance.modalDepth, 0, reason: button);
    }
  });
}
