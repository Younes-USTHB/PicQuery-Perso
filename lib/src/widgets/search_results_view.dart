import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:picquery_app/src/engine/api.dart';
import 'package:picquery_app/src/models/search_state.dart';
import 'package:picquery_app/src/utils/color_scheme.dart';
import 'package:picquery_app/src/utils/localization.dart';

/// A search result with its rank (position by relevance, 1 = best match)
/// and its score relative to the best match of the search (100 = best).
class RankedResult {
  const RankedResult({
    required this.result,
    required this.rank,
    required this.relativeScore,
  });

  final SearchResult result;
  final int rank;
  final int relativeScore;
}

/// Search results as a grid (1 to N per row) or a list, with a caption under
/// each image, a draggable scrollbar with a position bubble, and pinch to
/// change the number of columns.
class SearchResultsView extends StatefulWidget {
  const SearchResultsView({
    super.key,
    required this.entries,
    required this.viewMode,
    required this.columns,
    required this.newPaths,
    required this.onOpen,
    required this.onColumnsChanged,
    this.footer,
    this.onNearEnd,
  });

  final List<RankedResult> entries;

  final ResultsViewMode viewMode;
  final int columns;

  /// Results that were just loaded, shown with a "New" badge.
  final Set<String> newPaths;
  final void Function(int index) onOpen;
  final ValueChanged<int> onColumnsChanged;
  final Widget? footer;

  /// Called when the user scrolls close to the end of the results.
  final VoidCallback? onNearEnd;

  @override
  SearchResultsViewState createState() => SearchResultsViewState();
}

class SearchResultsViewState extends State<SearchResultsView> {
  static const _padding = 8.0;
  static const _listItemExtent = 88.0;

  final _controller = ScrollController();
  double _width = 0;
  bool _showBubble = false;
  Timer? _bubbleTimer;

  // Pinch tracking (raw pointers, so normal scrolling is not affected).
  final Map<int, Offset> _pointers = {};
  double? _pinchStartDistance;
  bool _pinchApplied = false;

  @override
  void dispose() {
    _bubbleTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  bool get _isGrid => widget.viewMode == ResultsViewMode.grid;

  int get _perRow => _isGrid ? widget.columns : 1;

  double _captionHeight(int columns) => columns <= 3 ? 40 : 22;

  double get _rowExtent {
    if (!_isGrid) return _listItemExtent;
    final cell = (_width - 2 * _padding - 8) / widget.columns;
    return cell + _captionHeight(widget.columns);
  }

  int get _firstVisibleIndex {
    if (!_controller.hasClients || widget.entries.isEmpty) return 0;
    final row = ((_controller.offset - _padding) / _rowExtent).floor();
    return (math.max(0, row) * _perRow).clamp(0, widget.entries.length - 1);
  }

  /// Path of the first visible result, to keep the view on it after the
  /// list is re-sorted.
  String? firstVisiblePath() => widget.entries.isEmpty
      ? null
      : widget.entries[_firstVisibleIndex].result.filePath;

  /// Scrolls so that [path] is at the top again (after a re-sort).
  void restoreAnchor(String? path) {
    if (path == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) return;
      final index = widget.entries.indexWhere(
        (entry) => entry.result.filePath == path,
      );
      if (index < 0) return;
      final offset = _padding + (index ~/ _perRow) * _rowExtent;
      _controller.jumpTo(
        offset.clamp(0.0, _controller.position.maxScrollExtent),
      );
    });
  }

  void scrollToTop() {
    if (_controller.hasClients) _controller.jumpTo(0);
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is ScrollUpdateNotification) {
      _bubbleTimer?.cancel();
      if (!_showBubble) setState(() => _showBubble = true);
      if (notification.metrics.extentAfter < 800) widget.onNearEnd?.call();
    } else if (notification is ScrollEndNotification) {
      _bubbleTimer?.cancel();
      _bubbleTimer = Timer(const Duration(milliseconds: 900), () {
        if (mounted) setState(() => _showBubble = false);
      });
      if (notification.metrics.extentAfter < 800) widget.onNearEnd?.call();
    }
    return false;
  }

  void _onPointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.position;
    if (_pointers.length == 2) {
      final points = _pointers.values.toList();
      _pinchStartDistance = (points[0] - points[1]).distance;
      _pinchApplied = false;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_pointers.containsKey(event.pointer)) return;
    _pointers[event.pointer] = event.position;
    final start = _pinchStartDistance;
    if (_pointers.length != 2 || start == null || start == 0) return;
    if (_pinchApplied || !_isGrid) return;
    final points = _pointers.values.toList();
    final ratio = (points[0] - points[1]).distance / start;
    if (ratio > 1.35) {
      _pinchApplied = true;
      widget.onColumnsChanged(widget.columns - 1); // spread: bigger images
    } else if (ratio < 0.7) {
      _pinchApplied = true;
      widget.onColumnsChanged(widget.columns + 1); // pinch: more per row
    }
  }

  /// On a computer: Ctrl + mouse wheel changes the number of columns.
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_isGrid) return;
    if (!HardwareKeyboard.instance.isControlPressed) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    widget.onColumnsChanged(widget.columns + (dy > 0 ? 1 : -1));
  }

  void _changeColumns(int delta) {
    if (_isGrid) widget.onColumnsChanged(widget.columns + delta);
  }

  void _onPointerUp(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.length < 2) _pinchStartDistance = null;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _width = constraints.maxWidth;
        // Ctrl + / Ctrl - also change the number of columns on a computer.
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.equal, control: true): () =>
                _changeColumns(-1),
            const SingleActivator(LogicalKeyboardKey.numpadAdd, control: true):
                () => _changeColumns(-1),
            const SingleActivator(LogicalKeyboardKey.minus, control: true): () =>
                _changeColumns(1),
            const SingleActivator(
              LogicalKeyboardKey.numpadSubtract,
              control: true,
            ): () =>
                _changeColumns(1),
          },
          child: Focus(
            autofocus: !(Platform.isAndroid || Platform.isIOS),
            child: Listener(
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUp,
          onPointerCancel: _onPointerUp,
          onPointerSignal: _onPointerSignal,
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: Stack(
              children: [
                RawScrollbar(
                  controller: _controller,
                  thumbVisibility: true,
                  interactive: true,
                  thickness: 10,
                  minThumbLength: 56,
                  radius: const Radius.circular(5),
                  thumbColor: context.colors.primary.withValues(alpha: 0.7),
                  padding: const EdgeInsets.only(right: 2, top: 4, bottom: 4),
                  child: CustomScrollView(
                    controller: _controller,
                    slivers: [
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(
                          _padding,
                          _padding,
                          _padding + 8,
                          _padding,
                        ),
                        sliver: _isGrid ? _buildGrid() : _buildList(),
                      ),
                      if (widget.footer != null)
                        SliverToBoxAdapter(child: widget.footer),
                      const SliverToBoxAdapter(child: SizedBox(height: 24)),
                    ],
                  ),
                ),
                if (_showBubble && widget.entries.length > 20)
                  Positioned.fill(
                    child: AnimatedBuilder(
                      animation: _controller,
                      builder: (context, _) => _PositionBubble(
                        controller: _controller,
                        label:
                            '#${_firstVisibleIndex + 1} / '
                            '${widget.entries.length}',
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
          ),
        );
      },
    );
  }

  Widget _buildGrid() {
    final columns = widget.columns;
    return SliverGrid(
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        mainAxisExtent: _rowExtent,
      ),
      delegate: SliverChildBuilderDelegate(
        (context, index) => _GridTile(
          entry: widget.entries[index],
          columns: columns,
          captionHeight: _captionHeight(columns),
          isNew: widget.newPaths.contains(
            widget.entries[index].result.filePath,
          ),
          onTap: () => widget.onOpen(index),
        ),
        childCount: widget.entries.length,
      ),
    );
  }

  Widget _buildList() {
    return SliverFixedExtentList(
      itemExtent: _listItemExtent,
      delegate: SliverChildBuilderDelegate(
        (context, index) => _ListTile(
          entry: widget.entries[index],
          isNew: widget.newPaths.contains(
            widget.entries[index].result.filePath,
          ),
          onTap: () => widget.onOpen(index),
        ),
        childCount: widget.entries.length,
      ),
    );
  }
}

String formatResultDate(BuildContext context, int? seconds) {
  if (seconds == null || seconds <= 0) return '';
  return MaterialLocalizations.of(
    context,
  ).formatShortDate(DateTime.fromMillisecondsSinceEpoch(seconds * 1000));
}

String _formatSize(int? bytes) {
  if (bytes == null || bytes <= 0) return '';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

String _scoreLabel(RankedResult entry) =>
    '#${entry.rank} · ${entry.relativeScore}%';

class _Thumbnail extends StatelessWidget {
  const _Thumbnail({required this.path, required this.isNew});

  final String path;
  final bool isNew;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final pixelRatio = MediaQuery.devicePixelRatioOf(context);
        return Stack(
          fit: StackFit.expand,
          children: [
            Image.file(
              File(path),
              cacheWidth: (constraints.maxWidth * pixelRatio).ceil(),
              fit: BoxFit.cover,
              errorBuilder: (context, _, _) => Center(
                child: Icon(
                  Icons.broken_image,
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
            if (isNew)
              Positioned(
                left: 4,
                top: 4,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.colors.primary,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    child: Text(
                      context.l10n.newResultBadge,
                      style: TextStyle(
                        color: context.colors.onPrimary,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _GridTile extends StatelessWidget {
  const _GridTile({
    required this.entry,
    required this.columns,
    required this.captionHeight,
    required this.isNew,
    required this.onTap,
  });

  final RankedResult entry;
  final int columns;
  final double captionHeight;
  final bool isNew;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = context.colors.onSurfaceVariant;
    final result = entry.result;
    final details = [
      if (result.albumName != null) result.albumName!,
      formatResultDate(context, result.modifiedTime),
    ].where((text) => text.isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.all(2),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: _Thumbnail(path: result.filePath, isNew: isNew),
              ),
            ),
            SizedBox(
              height: captionHeight - 4,
              child: Padding(
                padding: const EdgeInsets.only(left: 2, top: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _scoreLabel(entry),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: (columns <= 3
                              ? textTheme.labelMedium
                              : textTheme.labelSmall)
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    if (columns <= 3 && details.isNotEmpty)
                      Text(
                        details,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelSmall?.copyWith(color: muted),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ListTile extends StatelessWidget {
  const _ListTile({
    required this.entry,
    required this.isNew,
    required this.onTap,
  });

  final RankedResult entry;
  final bool isNew;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final muted = context.colors.onSurfaceVariant;
    final result = entry.result;
    final line2 = [
      if (result.albumName != null) result.albumName!,
      formatResultDate(context, result.modifiedTime),
    ].where((text) => text.isNotEmpty).join(' · ');
    final line3 = [
      if ((result.width ?? 0) > 0 && (result.height ?? 0) > 0)
        '${result.width}×${result.height}',
      _formatSize(result.fileSize),
    ].where((text) => text.isNotEmpty).join(' · ');
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 80,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: _Thumbnail(path: result.filePath, isNew: isNew),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    result.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (line2.isNotEmpty)
                    Text(
                      line2,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(color: muted),
                    ),
                  if (line3.isNotEmpty)
                    Text(
                      line3,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(color: muted),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '#${entry.rank}',
                  style: textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${entry.relativeScore}%',
                  style: textTheme.labelMedium?.copyWith(color: muted),
                ),
              ],
            ),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }
}

/// Bubble next to the scrollbar showing the current position while
/// scrolling or dragging the scrollbar.
class _PositionBubble extends StatelessWidget {
  const _PositionBubble({required this.controller, required this.label});

  final ScrollController controller;
  final String label;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        var fraction = 0.0;
        if (controller.hasClients &&
            controller.position.maxScrollExtent > 0) {
          fraction = (controller.offset / controller.position.maxScrollExtent)
              .clamp(0.0, 1.0);
        }
        const bubbleHeight = 32.0;
        final top = fraction * (constraints.maxHeight - bubbleHeight - 8) + 4;
        return Stack(
          children: [
            Positioned(
              right: 20,
              top: top,
              child: IgnorePointer(
                child: Material(
                  elevation: 2,
                  color: context.colors.primaryContainer,
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    height: bubbleHeight,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.center,
                    child: Text(
                      label,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: context.colors.onPrimaryContainer,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
