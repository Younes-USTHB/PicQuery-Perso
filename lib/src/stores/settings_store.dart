import 'dart:io';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:picquery_app/src/utils/app_data_dir.dart';

class SettingsStore {
  static const String _boxName = 'settings';
  static const String _themeModeKey = 'theme_mode';
  static const String _appLocaleKey = 'app_locale';
  static const String _autoUpdateIndexOnStartupKey =
      'auto_update_index_on_startup';
  static const String _autoIndexNewPhotosKey = 'auto_index_new_photos';
  static const String _searchResultLimitKey = 'search_result_limit';
  static const String _recentSearchesKey = 'recent_searches';
  static const String _recentViewedPhotosKey = 'recent_viewed_photos';
  static const String _privacyAgreementAcceptedKey =
      'privacy_agreement_accepted';

  static String? getSkippedUpdateVersion() =>
      _box.get('skipped_update_version') as String?;

  static Future<void> setSkippedUpdateVersion(String version) =>
      _box.put('skipped_update_version', version);

  static Future<void> init() async {
    if (Platform.isAndroid || Platform.isIOS) {
      await Hive.initFlutter();
    } else {
      // Own folder on computers, apart from the official PicQuery.
      Hive.init((await appDataDirectory()).path);
    }
    await Hive.openBox(_boxName);
  }

  static Box get _box => Hive.box(_boxName);

  static ThemeMode getThemeMode() {
    final index =
        _box.get(_themeModeKey, defaultValue: ThemeMode.system.index) as int;
    return ThemeMode.values[index];
  }

  static Future<void> setThemeMode(ThemeMode mode) async {
    await _box.put(_themeModeKey, mode.index);
  }

  static String getAppLocaleName() {
    return _box.get(_appLocaleKey, defaultValue: 'system') as String;
  }

  static Future<void> setAppLocaleName(String name) async {
    await _box.put(_appLocaleKey, name);
  }

  static bool getAutoUpdateIndexOnStartup() {
    return _box.get(_autoUpdateIndexOnStartupKey, defaultValue: false) == true;
  }

  static Future<void> setAutoUpdateIndexOnStartup(bool enabled) async {
    await _box.put(_autoUpdateIndexOnStartupKey, enabled);
  }

  /// Off by default: new photos are only flagged until the user updates.
  static bool getAutoIndexNewPhotos() {
    return _box.get(_autoIndexNewPhotosKey, defaultValue: false) == true;
  }

  static Future<void> setAutoIndexNewPhotos(bool enabled) async {
    await _box.put(_autoIndexNewPhotosKey, enabled);
  }

  static int getSearchResultLimit({required int defaultValue}) {
    final value = _box.get(_searchResultLimitKey, defaultValue: defaultValue);
    return value is int ? value : defaultValue;
  }

  static Future<void> setSearchResultLimit(int limit) async {
    await _box.put(_searchResultLimitKey, limit);
  }

  // ---- Search results display (PicQuery Perso) ----

  static const String _loadMoreResultsKey = 'search_load_more';
  static const String _resultsViewModeKey = 'search_view_mode';
  static const String _resultsGridColumnsKey = 'search_grid_columns';
  static const String _resultsSortFieldKey = 'search_sort_field';
  static const String _resultsSortReversedKey = 'search_sort_reversed';

  static const String _computeBackendKey = 'compute_backend';

  static String? getComputeBackend() {
    final value = _box.get(_computeBackendKey);
    return value is String ? value : null;
  }

  static Future<void> setComputeBackend(String value) =>
      _box.put(_computeBackendKey, value);

  static bool getLoadMoreResults() =>
      _box.get(_loadMoreResultsKey, defaultValue: false) == true;
  static Future<void> setLoadMoreResults(bool value) =>
      _box.put(_loadMoreResultsKey, value);

  static String? getResultsViewMode() {
    final value = _box.get(_resultsViewModeKey);
    return value is String ? value : null;
  }

  static Future<void> setResultsViewMode(String value) =>
      _box.put(_resultsViewModeKey, value);

  static int? getResultsGridColumns() {
    final value = _box.get(_resultsGridColumnsKey);
    return value is int ? value : null;
  }

  static Future<void> setResultsGridColumns(int value) =>
      _box.put(_resultsGridColumnsKey, value);

  static String? getResultsSortField() {
    final value = _box.get(_resultsSortFieldKey);
    return value is String ? value : null;
  }

  static Future<void> setResultsSortField(String value) =>
      _box.put(_resultsSortFieldKey, value);

  static bool getResultsSortReversed() =>
      _box.get(_resultsSortReversedKey, defaultValue: false) == true;
  static Future<void> setResultsSortReversed(bool value) =>
      _box.put(_resultsSortReversedKey, value);

  static List<String> getRecentSearches() {
    final value = _box.get(_recentSearchesKey);
    if (value is List) return value.cast<String>();
    return const [];
  }

  static Future<void> setRecentSearches(List<String> searches) async {
    await _box.put(_recentSearchesKey, searches);
  }

  static List<String> getRecentViewedPhotos() {
    final value = _box.get(_recentViewedPhotosKey);
    if (value is List) return value.whereType<String>().toList();
    return const [];
  }

  static Future<void> setRecentViewedPhotos(List<String> paths) async {
    await _box.put(_recentViewedPhotosKey, paths);
  }

  static bool getPrivacyAgreementAccepted() =>
      _box.get(_privacyAgreementAcceptedKey, defaultValue: false) == true &&
      _box.get('privacy_policy_version') == 2;

  static bool getAutomaticErrorReporting() =>
      getPrivacyAgreementAccepted() &&
      _box.get('automatic_error_reporting', defaultValue: false) == true;

  static Future<void> setAutomaticErrorReporting(bool enabled) =>
      _box.put('automatic_error_reporting', enabled);

  static Future<void> acceptPrivacyAgreement() async {
    await _box.put(_privacyAgreementAcceptedKey, true);
    await _box.put('privacy_policy_version', 2);
  }
}
