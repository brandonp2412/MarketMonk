import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:market_monk/touch_resampling.dart';
import 'package:material_ui/material_ui.dart';

const _frame = Duration(microseconds: 8333);
const _fingerStep = 12.0;

/// Drags a list at a steady finger speed on a 120 Hz frame clock, but hands
/// the touch events over in uneven batches (one frame gets two, the next
/// none), the way Android delivers them. Returns how far the list moved on
/// each frame once the drag is under way.
Future<List<double>> _dragSteps(WidgetTester tester) async {
  final controller = ScrollController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: ListView(
        controller: controller,
        children: [
          for (var i = 0; i < 200; i++) SizedBox(height: 80, child: Text('$i')),
        ],
      ),
    ),
  );

  final viewId = tester.view.viewId;
  final epoch = Duration(
    microseconds: tester.binding.clock.now().microsecondsSinceEpoch,
  );
  ui.PointerData event(int index, ui.PointerChange change) => ui.PointerData(
        viewId: viewId,
        change: change,
        physicalX: 300,
        physicalY: 1500 - index * _fingerStep,
        timeStamp: epoch + _frame * index - const Duration(microseconds: 500),
      );

  void send(List<ui.PointerData> data) => tester.binding.platformDispatcher
      .onPointerDataPacket!(ui.PointerDataPacket(data: data));

  send([event(0, ui.PointerChange.add), event(0, ui.PointerChange.down)]);
  var delivered = 1;
  final offsets = <double>[];
  for (var frame = 1; frame <= 60; frame++) {
    // Every fifth frame the newest event arrives one frame late.
    final due = frame % 5 == 2 ? frame - 1 : frame;
    send([
      for (; delivered <= due; delivered++)
        event(delivered, ui.PointerChange.move),
    ]);
    SchedulerBinding.instance.scheduleFrameCallback((_) {});
    await tester.pump(_frame);
    offsets.add(controller.offset);
  }
  send([event(delivered, ui.PointerChange.up)]);
  await tester.pumpAndSettle();

  return [
    for (var i = 20; i < offsets.length; i++) offsets[i] - offsets[i - 1],
  ];
}

void main() {
  tearDown(() {
    GestureBinding.instance
      ..resamplingEnabled = false
      ..samplingOffset = const Duration(milliseconds: -38);
  });

  test('samples about two frames back, within safe limits', () {
    expect(touchSamplingOffset(120).inMicroseconds, closeTo(-20667, 1));
    expect(touchSamplingOffset(60).inMilliseconds, -37);
    expect(touchSamplingOffset(240), const Duration(milliseconds: -16));
    expect(touchSamplingOffset(0).inMilliseconds, -37);
  });

  testWidgets('only phones and tablets resample touch', (tester) async {
    final binding = GestureBinding.instance;
    enableTouchResampling(binding, platform: TargetPlatform.linux);
    expect(binding.resamplingEnabled, isFalse);
    enableTouchResampling(binding, platform: TargetPlatform.android);
    expect(binding.resamplingEnabled, isTrue);
  });

  testWidgets('uneven touch batches make a drag stutter without resampling',
      (tester) async {
    // A zero offset hands each frame exactly the events that arrived before
    // it, which is what happens with resampling off.
    GestureBinding.instance
      ..resamplingEnabled = true
      ..samplingOffset = Duration.zero;
    final steps = await _dragSteps(tester);
    final step = _fingerStep / tester.view.devicePixelRatio;
    expect(steps, contains(closeTo(0, 0.01)));
    expect(steps, contains(closeTo(step * 2, 0.01)));
  });

  testWidgets('resampled drags move the same amount every frame',
      (tester) async {
    enableTouchResampling(
      GestureBinding.instance,
      platform: TargetPlatform.android,
      displays: tester.binding.platformDispatcher.displays,
    );
    GestureBinding.instance.samplingOffset = touchSamplingOffset(120);
    final steps = await _dragSteps(tester);
    final step = _fingerStep / tester.view.devicePixelRatio;
    for (final moved in steps) {
      expect(moved, closeTo(step, step * 0.05));
    }
  });

  testWidgets('pausing resampling nests and restores it', (tester) async {
    final binding = GestureBinding.instance..resamplingEnabled = true;
    pauseTouchResampling(binding);
    pauseTouchResampling(binding);
    expect(binding.resamplingEnabled, isFalse);
    resumeTouchResampling(binding);
    expect(binding.resamplingEnabled, isFalse);
    resumeTouchResampling(binding);
    expect(binding.resamplingEnabled, isTrue);
    resumeTouchResampling(binding);
    expect(binding.resamplingEnabled, isTrue);
  });

  testWidgets('resuming leaves resampling off when it was off', (tester) async {
    final binding = GestureBinding.instance..resamplingEnabled = false;
    pauseTouchResampling(binding);
    resumeTouchResampling(binding);
    expect(binding.resamplingEnabled, isFalse);
  });
}
