import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:picquery_app/src/engine/api.dart';
import 'package:picquery_app/src/managers/search_manager.dart';
import 'package:picquery_app/src/managers/indexing_manager.dart';
import 'package:watch_it/watch_it.dart';
import 'package:picquery_app/src/models/search_state.dart';
import 'package:picquery_app/src/utils/image_search_picker.dart';
import 'package:picquery_app/src/utils/toast_helper.dart';
import 'package:picquery_app/src/widgets/search_input_card.dart';
import 'package:picquery_app/src/widgets/result_count_dialog.dart';
import 'package:picquery_app/src/widgets/search_results_view.dart';
import 'package:picquery_app/src/view/image_preview_view.dart';
import 'package:picquery_app/src/utils/adaptive_display.dart';
import 'package:picquery_app/src/utils/color_scheme.dart';
import 'package:picquery_app/src/utils/localization.dart';
import 'package:picquery_app/src/widgets/report_problem_button.dart';

final _log = Logger('search_results_page');

class SearchResultsPage extends WatchingStatefulWidget {
  final List<SearchResult> results;
  final String? query;
  final String? realQuery; // 实际的查询字符串(可能是翻译为英文的)
  final SearchMode searchMode;
  final Object? error;

  const SearchResultsPage({
    super.key,
    required this.results,
    this.query,
    this.realQuery,
    required this.searchMode,
    this.error,
  });

  @override
  State<SearchResultsPage> createState() => _SearchResultsPageState();
}

class _SearchResultsPageState extends State<SearchResultsPage> {
  late final TextEditingController _queryController;
  late List<SearchResult> _results;
  // late String? _realQuery;
  bool _searching = false;
  int _searchRevision = 0;
  Object? _searchError;
  late SearchMode _searchMode;

  // ---- Load more ----
  bool _hasMore = false;
  bool _loadingMore = false;
  Set<String> _newPaths = const {};
  Timer? _newPathsTimer;

  // ---- Filters (applied to the loaded results) ----
  Set<String> _albumFilter = const {};
  SearchTimeRange _periodFilter = SearchTimeRange.anyTime;
  int _minScore = 0;

  final _viewKey = GlobalKey<SearchResultsViewState>();

  @override
  void initState() {
    super.initState();
    _queryController = TextEditingController(text: widget.query ?? '');
    _results = widget.results;
    _hasMore = _computeHasMore(_results, searchManager.resultLimit.value);
    _searchMode = widget.searchMode;
    _searchError = widget.error;
    // _realQuery = widget.realQuery;
  }

  @override
  void dispose() {
    _newPathsTimer?.cancel();
    _queryController.dispose();
    super.dispose();
  }

  bool _computeHasMore(List<SearchResult> results, int requested) =>
      results.length >= requested &&
      results.length < SearchManager.maxLoadedResults;

  /// A new search replaces the results: filters and "new" badges reset,
  /// the view goes back to the top.
  void _applyNewSearch(List<SearchResult> results) {
    _results = results;
    _hasMore = _computeHasMore(results, searchManager.resultLimit.value);
    _albumFilter = const {};
    _periodFilter = SearchTimeRange.anyTime;
    _minScore = 0;
    _newPaths = const {};
    _viewKey.currentState?.scrollToTop();
  }

  bool get _filtersActive =>
      _albumFilter.isNotEmpty ||
      _periodFilter != SearchTimeRange.anyTime ||
      _minScore > 0;

  List<RankedResult> _visibleEntries() {
    if (_results.isEmpty) return const [];
    final best = _results.map((r) => r.similarity).reduce(math.max);
    final ranked = <RankedResult>[
      for (var i = 0; i < _results.length; i++)
        RankedResult(
          result: _results[i],
          rank: i + 1,
          relativeScore: best > 0
              ? (100 * _results[i].similarity / best).round().clamp(0, 100)
              : 0,
        ),
    ];
    final after = _periodFilter.modifiedAfterSeconds(DateTime.now());
    final visible = ranked.where((entry) {
      final result = entry.result;
      if (_albumFilter.isNotEmpty &&
          !_albumFilter.contains(result.albumName ?? '')) {
        return false;
      }
      if (after != null && (result.modifiedTime ?? 0) < after) return false;
      return entry.relativeScore >= _minScore;
    }).toList();

    final field = searchManager.sortField.value;
    final direction = searchManager.sortReversed.value ? -1 : 1;
    int primary(RankedResult a, RankedResult b) => switch (field) {
      ResultsSortField.relevance => a.rank.compareTo(b.rank),
      ResultsSortField.date => (b.result.modifiedTime ?? 0).compareTo(
        a.result.modifiedTime ?? 0,
      ),
      ResultsSortField.fileName => _naturalCompare(
        a.result.fileName,
        b.result.fileName,
      ),
      ResultsSortField.album => _compareAlbums(
        a.result.albumName,
        b.result.albumName,
      ),
    };
    visible.sort((a, b) {
      final order = primary(a, b) * direction;
      return order != 0 ? order : a.rank.compareTo(b.rank);
    });
    return visible;
  }

  static int _compareAlbums(String? a, String? b) {
    if (a == b) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    return _naturalCompare(a, b);
  }

  /// Case-insensitive "natural" order: IMG_2 before IMG_10.
  static int _naturalCompare(String a, String b) {
    final chunk = RegExp(r'\d+|\D+');
    final ca = chunk.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
    final cb = chunk.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
    for (var i = 0; i < math.min(ca.length, cb.length); i++) {
      final x = ca[i];
      final y = cb[i];
      final nx = int.tryParse(x);
      final ny = int.tryParse(y);
      final order = nx != null && ny != null
          ? (nx != ny ? nx.compareTo(ny) : x.length.compareTo(y.length))
          : x.compareTo(y);
      if (order != 0) return order;
    }
    return ca.length.compareTo(cb.length);
  }

  /// Adds the next batch of results. In the default order they arrive at the
  /// end; in any other order the list is re-sorted and the view stays on the
  /// same photo.
  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || !searchManager.loadMoreResults.value) {
      return;
    }
    final batch = searchManager.resultLimit.value;
    final target = math.min(
      _results.length + batch,
      SearchManager.maxLoadedResults,
    );
    final anchor = searchManager.isDefaultOrder
        ? null
        : _viewKey.currentState?.firstVisiblePath();
    setState(() => _loadingMore = true);
    try {
      final more = await searchMoreResults(limit: target);
      if (!mounted) return;
      final known = {for (final r in _results) r.filePath};
      final added = more.where((r) => !known.contains(r.filePath)).toList();
      setState(() {
        _results = more.length >= _results.length ? more : _results;
        _hasMore = added.isNotEmpty && _computeHasMore(more, target);
        _newPaths = {for (final r in added) r.filePath};
      });
      _viewKey.currentState?.restoreAnchor(anchor);
      if (added.isNotEmpty) {
        Toast.showMessage(context.l10n.resultsAdded(added.length));
      }
      _newPathsTimer?.cancel();
      _newPathsTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _newPaths = const {});
      });
    } catch (error, stackTrace) {
      _log.severe('Loading more results failed.', error, stackTrace);
      if (mounted) Toast.showMessage(context.l10n.searchFailed(error));
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _onNearEnd() {
    if (searchManager.isDefaultOrder) unawaited(_loadMore());
  }

  /// Changes the number of results and re-runs the search with it.
  Future<void> _changeResultCount() async {
    final value = await showResultCountDialog(
      context,
      searchManager.resultLimit.value,
    );
    if (value == null || !mounted) return;
    searchManager.setResultLimit(value);
    if (_results.isEmpty && _searchError != null) return;
    setState(() => _searching = true);
    try {
      final results = await searchMoreResults(limit: value);
      if (!mounted) return;
      setState(() => _applyNewSearch(results));
    } catch (error, stackTrace) {
      _log.severe('Re-running the search failed.', error, stackTrace);
      if (mounted) Toast.showMessage(context.l10n.searchFailed(error));
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  void _openResult(List<RankedResult> entries, int index) {
    final result = entries[index].result;
    searchManager.addRecentViewedPhoto(result);
    showContentInDialogOrPage<void>(
      context: context,
      barrierDismissible: true,
      builder: (context) => ImagePreviewView(
        results: [for (final entry in entries) entry.result],
        initialIndex: index,
      ),
    );
  }

  bool _containsChinese(String text) => RegExp(r'[一-鿿]').hasMatch(text);

  Future<void> _searchByText() async {
    final query = _queryController.text.trim();
    if (query.isEmpty || _searching) return;

    setState(() => _searching = true);
    try {
      var searchQuery = query;
      if (_containsChinese(query)) {
        try {
          final startTime = DateTime.now();
          searchQuery = await translateZhToEn(sentence: query);
          final costTime = DateTime.now().difference(startTime).inMilliseconds;
          _log.info('Translation completed in $costTime ms.');
        } catch (error, stackTrace) {
          _log.severe(
            'Translation failed; using the original query.',
            error,
            stackTrace,
          );
          // Fallback to original query on translation failure
        }
      }

      final albumIds = searchManager.selectedAlbumIds.value.toList();
      final results = await searchByTextWithFilters(
        query: searchQuery,
        limit: searchManager.resultLimit.value,
        albumIds: albumIds,
        modifiedAfter: searchManager.timeRange.value.modifiedAfterSeconds(
          DateTime.now(),
        ),
      );
      searchManager.addRecentSearch(query);
      if (mounted) {
        setState(() {
          _applyNewSearch(results);
          _searchMode = SearchMode.text;
          _searchError = null;
          _searchRevision++;
          // _realQuery = searchQuery;
        });
      }
    } catch (e, stackTrace) {
      _log.severe('Text search failed.', e, stackTrace);
      if (mounted) {
        setState(() {
          _results = [];
          _searchError = e;
          _searchMode = SearchMode.text;
          _searchRevision++;
        });
        Toast.showMessage(context.l10n.searchFailed(e));
      }
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _searchByImage() async {
    if (_searching) return;
    setState(() => _searching = true);
    try {
      final albumIds = searchManager.selectedAlbumIds.value.toList();
      final results = await pickImageAndSearch(
        context,
        albumIds,
        limit: searchManager.resultLimit.value,
        modifiedAfter: searchManager.timeRange.value.modifiedAfterSeconds(
          DateTime.now(),
        ),
      );
      if (results != null && mounted) {
        setState(() {
          _applyNewSearch(results);
          _searchMode = SearchMode.image;
          _searchError = null;
          _searchRevision++;
          // _realQuery = null;
          _queryController.clear();
        });
      }
    } catch (e, stackTrace) {
      _log.severe('Image search failed.', e, stackTrace);
      if (mounted) {
        setState(() {
          _results = [];
          _searchError = e;
          _searchMode = SearchMode.image;
          _searchRevision++;
        });
        Toast.showMessage(context.l10n.imageSearchFailed(e));
      }
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final indexing = indexingManager;
    watch(indexing);
    // Rebuild when any display or sort setting changes.
    final viewMode = watchValue((SearchManager m) => m.viewMode);
    final columns = watchValue((SearchManager m) => m.gridColumns);
    watchValue((SearchManager m) => m.sortField);
    watchValue((SearchManager m) => m.sortReversed);
    watchValue((SearchManager m) => m.resultLimit);
    final loadMore = watchValue((SearchManager m) => m.loadMoreResults);
    final entries = _visibleEntries();

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 84,
        titleSpacing: 0,
        title: _buildSearchInput(),
        backgroundColor: context.colors.surface,
        surfaceTintColor: Colors.transparent,
        bottom: _searching
            ? const PreferredSize(
                preferredSize: Size.fromHeight(4),
                child: LinearProgressIndicator(),
              )
            : null,
      ),
      body: Column(
        children: [
          if (indexing.isIndexing)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Text(
                context.l10n.indexingResultsWarning,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: context.colors.onSurfaceVariant),
              ),
            ),
          if (_results.isNotEmpty) _buildToolbar(context, entries),
          Expanded(
            child: _results.isEmpty
                ? _buildEmptyState(context)
                : entries.isEmpty
                ? _buildNoMatchForFilters(context)
                : SearchResultsView(
                    key: _viewKey,
                    entries: entries,
                    viewMode: viewMode,
                    columns: columns,
                    newPaths: _newPaths,
                    onOpen: (index) => _openResult(entries, index),
                    onColumnsChanged: searchManager.setGridColumns,
                    onNearEnd: loadMore ? _onNearEnd : null,
                    footer: _buildFooter(context, loadMore),
                  ),
          ),
        ],
      ),
    );
  }

  Widget? _buildFooter(BuildContext context, bool loadMore) {
    if (!loadMore) return null;
    final limit = searchManager.resultLimit.value;
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_hasMore) {
      final defaultOrder = searchManager.isDefaultOrder;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Center(
          child: defaultOrder
              ? TextButton.icon(
                  onPressed: _loadMore,
                  icon: const Icon(Icons.expand_more_rounded),
                  label: Text(context.l10n.loadMoreShort(limit)),
                )
              : OutlinedButton.icon(
                  onPressed: _loadMore,
                  icon: const Icon(Icons.expand_more_rounded),
                  label: Text(context.l10n.loadMoreButton(limit)),
                ),
        ),
      );
    }
    if (_results.length > limit) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text(
            context.l10n.endOfResults,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    return null;
  }

  String _sortLabel(BuildContext context, ResultsSortField field) =>
      switch (field) {
        ResultsSortField.relevance => context.l10n.sortRelevance,
        ResultsSortField.date => context.l10n.sortDate,
        ResultsSortField.fileName => context.l10n.sortFileName,
        ResultsSortField.album => context.l10n.sortAlbum,
      };

  Widget _buildToolbar(BuildContext context, List<RankedResult> entries) {
    final l10n = context.l10n;
    final sortField = searchManager.sortField.value;
    final reversed = searchManager.sortReversed.value;
    final viewMode = searchManager.viewMode.value;
    final columns = searchManager.gridColumns.value;
    final activeFilters =
        (_albumFilter.isNotEmpty ? 1 : 0) +
        (_periodFilter != SearchTimeRange.anyTime ? 1 : 0) +
        (_minScore > 0 ? 1 : 0);
    final countText = entries.length == _results.length
        ? l10n.resultsCount(_results.length)
        : l10n.resultsShown(entries.length, _results.length);
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          Center(
            child: Text(
              countText,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Center(
            child: ActionChip(
              avatar: const Icon(Icons.format_list_numbered_rounded, size: 18),
              label: Text('${searchManager.resultLimit.value}'),
              tooltip: l10n.searchResultCount,
              onPressed: _changeResultCount,
            ),
          ),
          const SizedBox(width: 6),
          Center(
            child: PopupMenuButton<ResultsSortField>(
              tooltip: l10n.sortBy,
              initialValue: sortField,
              onSelected: searchManager.setSortField,
              itemBuilder: (context) => [
                for (final field in ResultsSortField.values)
                  CheckedPopupMenuItem(
                    value: field,
                    checked: field == sortField,
                    child: Text(_sortLabel(context, field)),
                  ),
              ],
              child: Chip(
                avatar: const Icon(Icons.sort_rounded, size: 18),
                label: Text(_sortLabel(context, sortField)),
              ),
            ),
          ),
          Center(
            child: IconButton(
              tooltip: l10n.reverseOrder,
              isSelected: reversed,
              onPressed: () => searchManager.setSortReversed(!reversed),
              icon: const Icon(Icons.swap_vert_rounded),
              selectedIcon: const Icon(Icons.swap_vert_circle_rounded),
            ),
          ),
          Center(
            child: PopupMenuButton<int>(
              tooltip: l10n.displayOptions,
              onSelected: (value) {
                if (value == 0) {
                  searchManager.setViewMode(ResultsViewMode.list);
                } else {
                  searchManager.setViewMode(ResultsViewMode.grid);
                  searchManager.setGridColumns(value);
                }
              },
              itemBuilder: (context) => [
                CheckedPopupMenuItem(
                  value: 0,
                  checked: viewMode == ResultsViewMode.list,
                  child: Text(l10n.viewList),
                ),
                for (
                  var n = SearchManager.minGridColumns;
                  n <= SearchManager.maxGridColumns;
                  n++
                )
                  CheckedPopupMenuItem(
                    value: n,
                    checked: viewMode == ResultsViewMode.grid && columns == n,
                    child: Text(l10n.viewGridColumns(n)),
                  ),
              ],
              icon: Icon(
                viewMode == ResultsViewMode.list
                    ? Icons.view_list_rounded
                    : Icons.grid_view_rounded,
              ),
            ),
          ),
          Center(
            child: IconButton(
              tooltip: l10n.filters,
              isSelected: activeFilters > 0,
              onPressed: _showFilters,
              icon: Badge(
                isLabelVisible: activeFilters > 0,
                label: Text('$activeFilters'),
                child: const Icon(Icons.filter_list_rounded),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showFilters() async {
    final albums = <String>{
      for (final r in _results)
        if (r.albumName != null && r.albumName!.isNotEmpty) r.albumName!,
    }.toList()..sort(_naturalCompare);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final l10n = sheetContext.l10n;
          final textTheme = Theme.of(sheetContext).textTheme;
          void update(VoidCallback change) {
            setState(change);
            setSheetState(() {});
          }

          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(l10n.filters, style: textTheme.titleLarge),
                      ),
                      TextButton(
                        onPressed: _filtersActive
                            ? () => update(() {
                                _albumFilter = const {};
                                _periodFilter = SearchTimeRange.anyTime;
                                _minScore = 0;
                              })
                            : null,
                        child: Text(l10n.resetFilters),
                      ),
                    ],
                  ),
                  if (albums.length > 1) ...[
                    const SizedBox(height: 8),
                    Text(l10n.albums, style: textTheme.titleSmall),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        FilterChip(
                          label: Text(l10n.all),
                          selected: _albumFilter.isEmpty,
                          onSelected: (_) =>
                              update(() => _albumFilter = const {}),
                        ),
                        for (final album in albums)
                          FilterChip(
                            label: Text(album),
                            selected: _albumFilter.contains(album),
                            onSelected: (selected) => update(() {
                              final next = {..._albumFilter};
                              selected ? next.add(album) : next.remove(album);
                              _albumFilter = next;
                            }),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(l10n.filterPeriod, style: textTheme.titleSmall),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final range in SearchTimeRange.values)
                        ChoiceChip(
                          label: Text(switch (range) {
                            SearchTimeRange.anyTime => l10n.timeAny,
                            SearchTimeRange.pastWeek => l10n.timeWeek,
                            SearchTimeRange.pastMonth => l10n.timeMonth,
                            SearchTimeRange.pastYear => l10n.timeYear,
                          }),
                          selected: _periodFilter == range,
                          onSelected: (_) =>
                              update(() => _periodFilter = range),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(l10n.filterMinScore, style: textTheme.titleSmall),
                  Slider(
                    value: _minScore.toDouble(),
                    max: 100,
                    divisions: 20,
                    label: l10n.filterMinScoreValue(_minScore),
                    onChanged: (value) =>
                        update(() => _minScore = value.round()),
                  ),
                  Text(
                    l10n.filterMinScoreValue(_minScore),
                    style: textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildNoMatchForFilters(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.filter_alt_off_rounded,
            size: 56,
            color: context.colors.outline,
          ),
          const SizedBox(height: 12),
          Text(
            context.l10n.noMatchesFound,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
          TextButton(
            onPressed: () => setState(() {
              _albumFilter = const {};
              _periodFilter = SearchTimeRange.anyTime;
              _minScore = 0;
            }),
            child: Text(context.l10n.resetFilters),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchInput() {
    return Padding(
      padding: const EdgeInsets.only(left: 8, right: 10, top: 12, bottom: 12),
      child: Center(
        child: ConstrainedBox(
          // 48px for the back button + the 568px search input used on the
          // search page. Centering this group also centers the button.
          constraints: const BoxConstraints(
            maxWidth: kSearchInputMaxWidth + 48,
          ),
          child: Row(
            children: [
              BackButton(onPressed: () => Navigator.of(context).maybePop()),
              Expanded(
                child: Hero(
                  tag: kSearchInputHeroTag,
                  createRectTween: (begin, end) =>
                      RectTween(begin: begin, end: end),
                  child: SearchInputCard(
                    queryController: _queryController,
                    onSearch: _searchByText,
                    onImageUpload: _searchByImage,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.search_off, size: 64, color: context.colors.outline),
          const SizedBox(height: 16),
          Text(
            context.l10n.noMatchesFound,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(color: context.colors.onSurfaceVariant),
          ),
          if (!_searching)
            ReportProblemButton(
              key: ValueKey(_searchRevision),
              source: _searchError == null ? 'empty_search' : 'search_error',
              error: _searchError,
              diagnostics: {
                'search_mode': _searchMode.name,
                'result_count': _results.length,
                'album_filter_count':
                    searchManager.selectedAlbumIds.value.length,
                'result_limit': searchManager.resultLimit.value,
                'indexing_in_progress': indexingManager.isIndexing,
              },
            ),
        ],
      ),
    );
  }
}
