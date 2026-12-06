import 'dart:io';

import 'package:flutter/services.dart';

/// Keeps indexing alive in the background on Android by running a
/// foreground service (with a notification) while an index is being built.
class BackgroundIndexing {
  static const _channel = MethodChannel('picquery/indexing_service');
  static bool _running = false;
  static DateTime _lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<void> start(String text) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('start', {'text': text});
      _running = true;
    } catch (_) {}
  }

  static Future<void> update(String text) async {
    if (!Platform.isAndroid || !_running) return;
    final now = DateTime.now();
    if (now.difference(_lastUpdate).inSeconds < 2) return;
    _lastUpdate = now;
    try {
      await _channel.invokeMethod('update', {'text': text});
    } catch (_) {}
  }

  static Future<void> stop() async {
    if (!Platform.isAndroid || !_running) return;
    _running = false;
    try {
      await _channel.invokeMethod('stop');
    } catch (_) {}
  }
}
