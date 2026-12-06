import 'dart:io';

import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:picquery_app/l10n/generated/app_localizations.dart';

/// Keeps indexing alive in the background on Android by running a
/// foreground service (with a notification) while an index is being built.
class BackgroundIndexing {
  static const _channel = MethodChannel('picquery/indexing_service');
  static bool _running = false;
  static DateTime _lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  static String _title() {
    try {
      return lookupAppLocalizations(PlatformDispatcher.instance.locale)
          .indexingNotificationTitle;
    } catch (_) {
      return lookupAppLocalizations(const Locale('en'))
          .indexingNotificationTitle;
    }
  }

  static Future<void> start(String text) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('start', {'title': _title(), 'text': text});
      _running = true;
    } catch (_) {}
  }

  static Future<void> update(String text) async {
    if (!Platform.isAndroid || !_running) return;
    final now = DateTime.now();
    if (now.difference(_lastUpdate).inSeconds < 2) return;
    _lastUpdate = now;
    try {
      await _channel.invokeMethod('update', {'title': _title(), 'text': text});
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
