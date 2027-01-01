import 'dart:ui' show Display;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';

/// Shortest and longest delay used when resampling touch input.
const _minSamplingOffset = Duration(microseconds: 16000);
const _maxSamplingOffset = Duration(microseconds: 38000);

/// How far behind each frame touch input should be sampled.
///
/// Android hands touch events to Flutter in batches that are not lined up
/// with Flutter's own frames. Without resampling, one frame can get two
/// batches and the next none, so a drag jumps two steps and then holds for a
/// frame. Sampling two frames back plus a little slack always leaves real
/// events on both sides of the sample time, so every frame moves the same
/// amount. Flutter's built-in default (38 ms) assumes 60 Hz; on 120 Hz phones
/// two frames is about 21 ms, which keeps the content closer to the finger.
Duration touchSamplingOffset(double refreshRate) {
  final rate = refreshRate.isFinite && refreshRate >= 30 ? refreshRate : 60.0;
  final frame = 1e6 / rate;
  final micros = (2 * frame + 4000).round().clamp(
        _minSamplingOffset.inMicroseconds,
        _maxSamplingOffset.inMicroseconds,
      );
  return Duration(microseconds: -micros);
}

/// Turns on touch resampling for phones and tablets so drags scroll smoothly.
void enableTouchResampling(
  GestureBinding binding, {
  required TargetPlatform platform,
  Iterable<Display>? displays,
}) {
  if (kIsWeb) return;
  if (platform != TargetPlatform.android && platform != TargetPlatform.iOS) {
    return;
  }
  var refreshRate = 0.0;
  for (final display in displays ?? const <Display>[]) {
    if (display.refreshRate > refreshRate) refreshRate = display.refreshRate;
  }
  binding
    ..resamplingEnabled = true
    ..samplingOffset = touchSamplingOffset(refreshRate);
}

var _pauseCount = 0;
var _resumeResampling = false;

/// Stops resampling touch input until [resumeTouchResampling] is called.
///
/// Resampling smooths scrolling but reads the finger about two frames late,
/// which a chart tooltip that tracks the finger shows as lag. Calls nest: the
/// first pause turns resampling off and the last resume restores it.
void pauseTouchResampling([GestureBinding? binding]) {
  final gestures = binding ?? GestureBinding.instance;
  if (_pauseCount++ == 0) {
    _resumeResampling = gestures.resamplingEnabled;
    gestures.resamplingEnabled = false;
  }
}

/// Undoes one [pauseTouchResampling] call.
void resumeTouchResampling([GestureBinding? binding]) {
  if (_pauseCount == 0) return;
  if (--_pauseCount == 0 && _resumeResampling) {
    (binding ?? GestureBinding.instance).resamplingEnabled = true;
  }
}
