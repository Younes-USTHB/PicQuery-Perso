import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:logging/logging.dart';
import 'package:picquery_app/l10n/generated/app_localizations.dart';

/// Keeps indexing alive in the background on Android by running a
/// foreground service (with a notification) while an index is being built.
///
/// Android 12+ only lets an app start a foreground service while it is in
/// the foreground. So:
/// - a start that Android refuses (the app was in the background) is retried
///   as soon as the app comes back to the foreground;
/// - stopping is delayed a few seconds, so back-to-back work (loading an
///   album then indexing it, or the next album of the queue) keeps the same
///   service instead of having to start a new one from the background.
class BackgroundIndexing {
  static const _channel = MethodChannel('picquery/indexing_service');
  static final _log = Logger('BackgroundIndexing');
  static const _stopDelay = Duration(seconds: 5);

  /// Indexing work is active, so the service should be running.
  static bool _wanted = false;
  static String _text = '';
  static Timer? _stopTimer;
  static AppLifecycleListener? _lifecycle;
  static DateTime _lastUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  static String _title() {
    try {
      return lookupAppLocalizations(
        PlatformDispatcher.instance.locale,
      ).indexingNotificationTitle;
    } catch (_) {
      return lookupAppLocalizations(
        const Locale('en'),
      ).indexingNotificationTitle;
    }
  }

  static void _ensureLifecycleListener() {
    _lifecycle ??= AppLifecycleListener(
      onResume: () {
        if (_wanted) unawaited(_startNow());
      },
    );
  }

  static Future<void> start(String text) async {
    if (!Platform.isAndroid) return;
    _ensureLifecycleListener();
    _stopTimer?.cancel();
    _stopTimer = null;
    _wanted = true;
    _text = text;
    await _startNow();
  }

  static Future<bool> _startNow() async {
    try {
      await _channel.invokeMethod('start', {'title': _title(), 'text': _text});
      return true;
    } catch (error) {
      _log.warning(
        'Could not start the background indexing service (the app was '
        'probably in the background). Retrying when the app is opened.',
        error,
      );
      return false;
    }
  }

  static Future<void> update(String text) async {
    if (!Platform.isAndroid || !_wanted) return;
    _text = text;
    final now = DateTime.now();
    if (now.difference(_lastUpdate).inSeconds < 2) return;
    _lastUpdate = now;
    try {
      await _channel.invokeMethod('update', {'title': _title(), 'text': text});
    } catch (_) {}
  }

  static void stop() {
    if (!Platform.isAndroid || !_wanted) return;
    _wanted = false;
    _stopTimer?.cancel();
    _stopTimer = Timer(_stopDelay, () async {
      _stopTimer = null;
      if (_wanted) return;
      try {
        await _channel.invokeMethod('stop');
      } catch (_) {}
    });
  }

  /// Whether the service is running and whether its notification can be
  /// shown. Null when unknown (other platforms, or an error).
  static Future<({bool running, bool notificationsEnabled})?> status() async {
    if (!Platform.isAndroid) return null;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'status',
      );
      if (result == null) return null;
      return (
        running: result['running'] == true,
        notificationsEnabled: result['notificationsEnabled'] != false,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> openNotificationSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('openNotificationSettings');
    } catch (_) {}
  }
}
