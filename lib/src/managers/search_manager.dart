import 'package:flutter/foundation.dart';
import 'package:picquery_app/src/engine/api.dart';
import 'package:picquery_app/src/models/search_state.dart';
import 'package:picquery_app/src/stores/settings_store.dart';
import 'package:watch_it/watch_it.dart';

SearchManager get searchManager => di<SearchManager>();

class SearchManager {
  static const int maxRecentSearches = 10;
  static const int maxRecentViewedPhotos = 10;
  static const int defaultResultLimit = 50;
  static const int minResultLimit = 1;
  static const int maxResultLimit = 1000;

  /// Upper bound of results kept when "load more" keeps adding batches.
  static const int maxLoadedResults = 5000;
  static const int minGridColumns = 1;
  static const int maxGridColumns = 6;
  static const int defaultGridColumns = 3;

  final selectedAlbumIds = ValueNotifier<Set<int>>({});
  final resultLimit = ValueNotifier<int>(_storedResultLimit());

  /// Fetch more results (batches of [resultLimit]) when reaching the end.
  final loadMoreResults = ValueNotifier<bool>(
    SettingsStore.getLoadMoreResults(),
  );
  final viewMode = ValueNotifier<ResultsViewMode>(
    ResultsViewMode.values
            .where((m) => m.name == SettingsStore.getResultsViewMode())
            .firstOrNull ??
        ResultsViewMode.grid,
  );
  final gridColumns = ValueNotifier<int>(
    (SettingsStore.getResultsGridColumns() ?? defaultGridColumns).clamp(
      minGridColumns,
      maxGridColumns,
    ),
  );
  final sortField = ValueNotifier<ResultsSortField>(
    ResultsSortField.values
            .where((f) => f.name == SettingsStore.getResultsSortField())
            .firstOrNull ??
        ResultsSortField.relevance,
  );
  final sortReversed = ValueNotifier<bool>(
    SettingsStore.getResultsSortReversed(),
  );

  /// Default order (best match first): new results naturally go at the end.
  bool get isDefaultOrder =>
      sortField.value == ResultsSortField.relevance && !sortReversed.value;

  void setLoadMoreResults(bool value) {
    loadMoreResults.value = value;
    SettingsStore.setLoadMoreResults(value);
  }

  void setViewMode(ResultsViewMode mode) {
    viewMode.value = mode;
    SettingsStore.setResultsViewMode(mode.name);
  }

  void setGridColumns(int columns) {
    final value = columns.clamp(minGridColumns, maxGridColumns);
    if (value == gridColumns.value) return;
    gridColumns.value = value;
    SettingsStore.setResultsGridColumns(value);
  }

  void setSortField(ResultsSortField field) {
    sortField.value = field;
    SettingsStore.setResultsSortField(field.name);
  }

  void setSortReversed(bool value) {
    sortReversed.value = value;
    SettingsStore.setResultsSortReversed(value);
  }
  final timeRange = ValueNotifier<SearchTimeRange>(SearchTimeRange.anyTime);
  final isCustomScope = ValueNotifier<bool>(false);
  final recentSearches = ValueNotifier<List<String>>(
    SettingsStore.getRecentSearches(),
  );
  final recentViewedPhotos = ValueNotifier<List<SearchResult>>(
    SettingsStore.getRecentViewedPhotos()
        .map(
          (path) => SearchResult(
            filePath: path,
            fileName: Uri.file(path).pathSegments.last,
            similarity: 0,
          ),
        )
        .toList(),
  );

  void setSelectedAlbumIds(Set<int> ids) {
    selectedAlbumIds.value = ids;
    isCustomScope.value = ids.isNotEmpty;
  }

  void clearScope() {
    selectedAlbumIds.value = {};
    isCustomScope.value = false;
  }

  void clearFilters() {
    clearScope();
    timeRange.value = SearchTimeRange.anyTime;
  }

  void setResultLimit(int limit) {
    if (limit < minResultLimit || limit > maxResultLimit) return;
    resultLimit.value = limit;
    SettingsStore.setSearchResultLimit(limit);
  }

  static int _storedResultLimit() {
    final value = SettingsStore.getSearchResultLimit(
      defaultValue: defaultResultLimit,
    );
    return value >= minResultLimit && value <= maxResultLimit
        ? value
        : defaultResultLimit;
  }

  /// Records a search query: moves it to the front (deduped) and caps the
  /// list at [maxRecentSearches], persisting to [SettingsStore].
  void addRecentSearch(String query) {
    if (query.trim().isEmpty) return;
    final updated = List<String>.from(recentSearches.value)..remove(query);
    updated.insert(0, query);
    if (updated.length > maxRecentSearches) {
      updated.removeRange(maxRecentSearches, updated.length);
    }
    recentSearches.value = updated;
    SettingsStore.setRecentSearches(updated);
  }

  /// Removes all persisted recent text searches.
  Future<void> clearRecentSearches() async {
    recentSearches.value = const [];
    await SettingsStore.setRecentSearches(const []);
  }

  /// Records a photo opened from search results, newest first and deduplicated.
  void addRecentViewedPhoto(SearchResult result) {
    final updated = List<SearchResult>.from(recentViewedPhotos.value)
      ..removeWhere((item) => item.filePath == result.filePath)
      ..insert(0, result);
    if (updated.length > maxRecentViewedPhotos) {
      updated.removeRange(maxRecentViewedPhotos, updated.length);
    }
    recentViewedPhotos.value = updated;
    SettingsStore.setRecentViewedPhotos(
      updated.map((item) => item.filePath).toList(),
    );
  }

  /// Removes all persisted recently viewed photos.
  Future<void> clearRecentViewedPhotos() async {
    recentViewedPhotos.value = const [];
    await SettingsStore.setRecentViewedPhotos(const []);
  }
}
