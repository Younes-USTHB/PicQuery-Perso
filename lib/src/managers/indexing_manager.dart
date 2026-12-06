import 'dart:async';

import 'package:logging/logging.dart';

import 'package:flutter/material.dart';
import 'package:picquery_app/src/engine/api.dart';
import 'package:picquery_app/src/engine/api.dart' as api;
import 'package:photo_manager/photo_manager.dart';
import 'package:picquery_app/src/managers/album_manager.dart';
import 'package:picquery_app/src/utils/path_selector.dart';
import 'package:picquery_app/src/utils/adaptive_display.dart';
import 'package:picquery_app/src/stores/settings_store.dart';
import 'package:picquery_app/src/utils/toast_helper.dart';
import 'package:picquery_app/src/utils/background_indexing.dart';
import 'package:picquery_app/src/utils/localization.dart';
import 'package:watch_it/watch_it.dart';

IndexingManager get indexingManager => di<IndexingManager>();

enum AlbumUpdateStatus { idle, checking, updateAvailable, upToDate }

class IndexingManager extends ChangeNotifier {
  Object? lastIndexingError;
  final autoUpdateIndexOnStartup = ValueNotifier<bool>(
    SettingsStore.getAutoUpdateIndexOnStartup(),
  );

  /// When on, photos that appear while the app runs are indexed right away;
  /// when off they are only flagged as an available update.
  final autoIndexNewPhotos = ValueNotifier<bool>(
    SettingsStore.getAutoIndexNewPhotos(),
  );
  Timer? _galleryChangeDebounce;
  bool _isWatchingGallery = false;
  bool _galleryChangedWhileBusy = false;

  /// Albums waiting to be indexed after the current one, in order.
  final List<String> _queuedAlbumPaths = [];

  bool isAlbumQueued(String albumPath) =>
      _queuedAlbumPaths.contains(albumPath);
  AppLifecycleListener? _lifecycleListener;

  bool isIndexing = false;
  DateTime? startTime;
  String albumName = '';
  int current = 0;
  int total = 0;
  int alreadyIndexed = 0;
  int _speedBaseline = 0;
  final Set<String> _pausedAlbumPaths = {};

  AlbumUpdateStatus albumUpdateStatus = .idle;
  int pendingUpdateCount = 0;
  Set<String> updateAvailableAlbumPaths = const {};
  Map<String, int> pendingUpdateCountsByAlbum = const {};
  final Map<String, Object> _errorsByAlbum = {};
  final Map<String, Map<String, IndexImageFailure>> _failuresByAlbum = {};

  Map<String, List<IndexImageFailure>> get failuresByAlbum => Map.unmodifiable({
    for (final entry in _failuresByAlbum.entries)
      entry.key: List<IndexImageFailure>.unmodifiable(entry.value.values),
  });

  bool hasImageFailures(String albumPath) =>
      _failuresByAlbum[albumPath]?.isNotEmpty ?? false;

  void _recordFailure(IndexProgress progress) {
    final failure = progress.failure;
    if (failure == null) return;
    (_failuresByAlbum[failure.albumPath] ??= {})[failure.filePath] = failure;
  }

  String? currentPath;
  String? currentAlbum;

  final _navigateToManageTabController = StreamController<void>.broadcast();
  Stream<void> get onNavigateToManageTab =>
      _navigateToManageTabController.stream;

  StreamSubscription<IndexProgress>? _subscription;
  Set<String> _activeAlbumPaths = const {};
  bool _isPausing = false;
  bool _isAddingAlbum = false;
  bool _isLoadingAlbum = false;
  Future<void>? _pauseFuture;
  Timer? _upToDateResetTimer;

  bool get isPausing => _isPausing;

  bool isIndexingAlbum(String albumPath) =>
      isIndexing && _activeAlbumPaths.contains(albumPath);

  int pendingUpdateCountForAlbum(String albumPath) =>
      pendingUpdateCountsByAlbum[albumPath] ?? 0;

  bool isAlbumPaused(String albumPath) => _pausedAlbumPaths.contains(albumPath);

  Object? errorForAlbum(String albumPath) => _errorsByAlbum[albumPath];

  void start(String albumName, {int alreadyIndexed = 0}) {
    lastIndexingError = null;
    isIndexing = true;
    startTime = DateTime.now();
    this.albumName = albumName;
    this.alreadyIndexed = alreadyIndexed;
    _speedBaseline = alreadyIndexed;
    current = 0;
    total = 0;
    currentPath = null;
    currentAlbum = null;
    BackgroundIndexing.start(albumName);
    notifyListeners();
  }

  void updateProgress(int current, int total) {
    this.current = current;
    this.total = total;
    BackgroundIndexing.update('$albumName : $current / $total');
    notifyListeners();
  }

  double get imagesPerSecond {
    final startedAt = startTime;
    if (startedAt == null) return 0;
    final elapsedSeconds =
        DateTime.now().difference(startedAt).inMilliseconds / 1000;
    if (elapsedSeconds <= 0) return 0;
    return (current - _speedBaseline).clamp(0, current) / elapsedSeconds;
  }

  void complete() {
    isIndexing = false;
    BackgroundIndexing.stop();
    notifyListeners();
  }

  void stop() {
    isIndexing = false;
    BackgroundIndexing.stop();
    notifyListeners();
  }

  Future<void> pause({bool refreshUpdates = true}) {
    final ongoingPause = _pauseFuture;
    if (ongoingPause != null) return ongoingPause;
    if (!isIndexing) return Future.value();

    final operation = _pauseAndRefresh(refreshUpdates: refreshUpdates);
    _pauseFuture = operation;
    return operation.whenComplete(() {
      if (identical(_pauseFuture, operation)) _pauseFuture = null;
    });
  }

  Future<void> _pauseAndRefresh({required bool refreshUpdates}) async {
    _isPausing = true;
    notifyListeners();

    _pausedAlbumPaths.addAll(_activeAlbumPaths);
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();

    isIndexing = false;
    BackgroundIndexing.stop();
    _isPausing = false;
    _activeAlbumPaths = const {};
    albumUpdateStatus = .idle;
    notifyListeners();

    await albumManager.reload();
    if (refreshUpdates) {
      await checkForUpdates(showToast: false);
    }
    _startNextQueued();
  }

  void reset() {
    isIndexing = false;
    BackgroundIndexing.stop();
    startTime = null;
    albumName = '';
    current = 0;
    total = 0;
    alreadyIndexed = 0;
    _speedBaseline = 0;
    _pausedAlbumPaths.clear();
    albumUpdateStatus = .idle;
    pendingUpdateCount = 0;
    updateAvailableAlbumPaths = const {};
    pendingUpdateCountsByAlbum = const {};
    currentPath = null;
    currentAlbum = null;
    _activeAlbumPaths = const {};
    _errorsByAlbum.clear();
    _failuresByAlbum.clear();
    lastIndexingError = null;
    _isPausing = false;
    notifyListeners();
  }

  /// Refresh both album records and the engine's pending-update snapshot before
  /// allowing another indexing task to start.
  Future<void> _finishIndexing(VoidCallback? onDone) async {
    try {
      await albumManager.reload();
      await checkForUpdates(showToast: false);
      if (_galleryChangedWhileBusy) {
        _galleryChangedWhileBusy = false;
        _scheduleGalleryCheck(const Duration(seconds: 3));
      }
      _startNextQueued();
    } catch (error, stackTrace) {
      Logger(
        'IndexingManager',
      ).severe('Failed to refresh albums after indexing.', error, stackTrace);
    } finally {
      complete();
      onDone?.call();
    }
  }

  void startIndexing(
    String path,
    String displayName, {
    int alreadyIndexed = 0,
    List<String>? imagePaths,
    bool isUpdate = false,
    bool incremental = false,
    VoidCallback? onDone,
    void Function(Object error)? onError,
  }) {
    if (isIndexing || _isPausing) return;
    start(displayName, alreadyIndexed: alreadyIndexed);
    _activeAlbumPaths = {path};
    _pausedAlbumPaths.remove(path);
    _errorsByAlbum.remove(path);
    _failuresByAlbum.remove(path);
    notifyListeners();

    Stream<IndexProgress> stream;
    if (imagePaths != null) {
      stream = api.indexImages(
        albumName: path,
        displayName: displayName,
        imagePaths: imagePaths,
        isUpdate: isUpdate,
        incremental: incremental,
      );
    } else {
      stream = api.indexAlbum(albumPath: path, isUpdate: isUpdate);
    }

    _subscription?.cancel();
    var hasReloadedAlbums = false;
    _subscription = stream.listen(
      (progress) {
        _recordFailure(progress);
        currentPath = progress.currentPath;
        currentAlbum = progress.currentAlbum;
        // The first event includes images indexed before this run.
        if (!hasReloadedAlbums) {
          _speedBaseline = progress.current;
        }
        updateProgress(progress.current, progress.total);
        // A new album record is created before the first progress event. Reload
        // once so its card can show the in-place indexing state immediately.
        if (!hasReloadedAlbums) {
          hasReloadedAlbums = true;
          unawaited(albumManager.reload());
        }
      },
      onDone: () {
        if (lastIndexingError == null) _errorsByAlbum.remove(path);
        _subscription = null;
        _activeAlbumPaths = const {};
        unawaited(_finishIndexing(onDone));
      },
      onError: (Object error, StackTrace stackTrace) {
        lastIndexingError = error;
        Logger('IndexingManager')
            .severe('Album indexing failed.', error, stackTrace);
        _errorsByAlbum[path] = error;
        _subscription = null;
        _activeAlbumPaths = const {};
        stop();
        onError?.call(error);
        _startNextQueued();
      },
      cancelOnError: true,
    );
  }

  /// Checks indexed albums for file changes.
  ///
  /// Set [showToast] to false for background checks, such as the one run when
  /// the app starts. Set [updateAutomatically] to apply detected changes as
  /// an incremental index update after the check completes.
  Future<void> checkForUpdates({
    BuildContext? context,
    bool showToast = true,
    bool updateAutomatically = false,
  }) async {
    _upToDateResetTimer?.cancel();
    albumUpdateStatus = .checking;
    updateAvailableAlbumPaths = const {};
    pendingUpdateCount = 0;
    pendingUpdateCountsByAlbum = const {};
    notifyListeners();

    try {
      final results = await api.checkForUpdates();
      var totalNew = results.fold<int>(0, (sum, r) => sum + r.newCount);
      final updatePaths = results.map((r) => r.albumPath).toSet();
      final updateCounts = {
        for (final result in results) result.albumPath: result.newCount,
      };
      // Mobile albums are MediaStore collections, not file-system albums, so
      // the engine's directory scan cannot inspect them. Compare their current
      // asset count here; pressing continue performs the full path-level sync.
      if (isMobile) {
        await albumManager.reload();
        // Only the photo count is compared: listing every photo of a big
        // album here took minutes after each pause.
        for (final album in albumManager.albums.value) {
          final count = await mobileAlbumAssetCount(album.albumPath);
          if (count == null) continue;
          if (count != album.totalImageCount || !album.isIndexComplete) {
            updatePaths.add(album.albumPath);
            final pending = (count - album.imageCount).abs();
            updateCounts[album.albumPath] = pending;
            totalNew += pending;
          }
        }
      }
      updateAvailableAlbumPaths = updatePaths;
      pendingUpdateCountsByAlbum = updateCounts;

      if (updatePaths.isNotEmpty) {
        albumUpdateStatus = .updateAvailable;
        pendingUpdateCount = totalNew;
        if (updateAutomatically) {
          startUpdateIndexing(onDone: () => albumManager.reload());
        }
      } else {
        updateAvailableAlbumPaths = const {};
        pendingUpdateCountsByAlbum = const {};
        setIndexingStatusUpToDate();
        if (showToast) {
          if (context != null && context.mounted) {
            Toast.showMessage(context.l10n.indexUpToDate);
          }
        }
      }
    } catch (e) {
      albumUpdateStatus = .idle;
      updateAvailableAlbumPaths = const {};
      pendingUpdateCountsByAlbum = const {};
      if (showToast) {
        if (context != null && context.mounted) {
          Toast.showMessage(context.l10n.checkUpdatesFailed(e));
        }
      }
    }

    notifyListeners();
  }

  Future<void> setAutoUpdateIndexOnStartup(bool enabled) async {
    autoUpdateIndexOnStartup.value = enabled;
    await SettingsStore.setAutoUpdateIndexOnStartup(enabled);
  }

  Future<void> setAutoIndexNewPhotos(bool enabled) async {
    autoIndexNewPhotos.value = enabled;
    await SettingsStore.setAutoIndexNewPhotos(enabled);
    if (enabled) _scheduleGalleryCheck(const Duration(seconds: 1));
  }

  /// Listens for gallery changes (new photo taken, downloaded, deleted) and
  /// for the app coming back to the foreground, so new photos are detected
  /// within seconds instead of only at the next startup.
  void startWatchingGallery() {
    if (!isMobile || _isWatchingGallery) return;
    _isWatchingGallery = true;
    PhotoManager.addChangeCallback((_) => _scheduleGalleryCheck());
    unawaited(PhotoManager.startChangeNotify());
    _lifecycleListener = AppLifecycleListener(
      onResume: () => _scheduleGalleryCheck(const Duration(seconds: 2)),
    );
  }

  /// Debounced: a burst of changes (several photos at once) triggers one
  /// check.
  void _scheduleGalleryCheck([Duration delay = const Duration(seconds: 8)]) {
    _galleryChangeDebounce?.cancel();
    _galleryChangeDebounce = Timer(delay, () {
      if (isIndexing ||
          _isPausing ||
          _isLoadingAlbum ||
          albumUpdateStatus == .checking) {
        // Checked again once the current task has finished.
        _galleryChangedWhileBusy = true;
        return;
      }
      unawaited(
        checkForUpdates(
          showToast: false,
          updateAutomatically: autoIndexNewPhotos.value,
        ),
      );
    });
  }

  void startUpdateIndexing({
    VoidCallback? onDone,
    void Function(Object error)? onError,
  }) {
    if (isIndexing || _isPausing || albumUpdateStatus == .checking) return;
    final pathsBeingUpdated = updateAvailableAlbumPaths;
    // Mobile albums are MediaStore collections: the engine's folder-based
    // update pass cannot see them, so this button used to do nothing for
    // them. Update each one through the mobile path instead.
    if (isMobile) {
      unawaited(_runMobileUpdates(pathsBeingUpdated.toList(), onDone));
      return;
    }
    start('增量更新');
    _activeAlbumPaths = pathsBeingUpdated;
    _pausedAlbumPaths.removeAll(pathsBeingUpdated);
    for (final path in pathsBeingUpdated) {
      _errorsByAlbum.remove(path);
      _failuresByAlbum.remove(path);
    }
    notifyListeners();
    albumUpdateStatus = .idle;
    updateAvailableAlbumPaths = const {};
    pendingUpdateCountsByAlbum = const {};

    final stream = api.indexPendingUpdates();

    _subscription?.cancel();
    _subscription = stream.listen(
      (progress) {
        _recordFailure(progress);
        currentPath = progress.currentPath;
        currentAlbum = progress.currentAlbum;
        updateProgress(progress.current, progress.total);
      },
      onDone: () {
        for (final path in pathsBeingUpdated) {
          if (lastIndexingError == null) _errorsByAlbum.remove(path);
        }
        _subscription = null;
        _activeAlbumPaths = const {};
        unawaited(_finishIndexing(onDone));
      },
      onError: (Object error, StackTrace stackTrace) {
        lastIndexingError = error;
        Logger('IndexingManager')
            .severe('Incremental indexing failed.', error, stackTrace);
        for (final path in pathsBeingUpdated) {
          _errorsByAlbum[path] = error;
        }
        _subscription = null;
        _activeAlbumPaths = const {};
        albumUpdateStatus = .idle;
        stop();
        onError?.call(error);
      },
      cancelOnError: true,
    );
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _upToDateResetTimer?.cancel();
    _navigateToManageTabController.close();
    _galleryChangeDebounce?.cancel();
    _lifecycleListener?.dispose();
    autoUpdateIndexOnStartup.dispose();
    autoIndexNewPhotos.dispose();
    super.dispose();
  }

  Future<void> pickAndIndexAlbum(BuildContext context) async {
    if (isIndexing || _isAddingAlbum) return;
    _isAddingAlbum = true;
    try {
      final result = await pickIndexPathToIndex(context);
      if (result == null || !context.mounted) return;
      await _indexSelectedAlbum(context, result);
    } finally {
      _isAddingAlbum = false;
    }
  }

  Future<void> indexDroppedAlbum(
    BuildContext context,
    PathSelectionResult selection,
  ) async {
    if (_isAddingAlbum) return;
    if (isIndexing) {
      Toast.showMessage(context.l10n.addAlbumWhileIndexing);
      return;
    }
    _isAddingAlbum = true;
    try {
      await _indexSelectedAlbum(context, selection);
    } finally {
      _isAddingAlbum = false;
    }
  }

  Future<void> _indexSelectedAlbum(
    BuildContext context,
    PathSelectionResult result,
  ) async {
    if (!context.mounted || isIndexing) return;
    final albums = albumManager.albums.value;
    final existingAlbum = albums
        .where((f) => f.albumPath == result.path)
        .firstOrNull;
    final alreadyIndexed = existingAlbum != null;

    if (alreadyIndexed) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.l10n.alreadyIndexed),
          content: Text(context.l10n.alreadyIndexedMessage),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.l10n.update),
            ),
          ],
        ),
      );

      if (confirmed != true || !context.mounted) return;
    }

    if (isIndexing) return;
    _navigateToManageTabController.add(null);

    startIndexing(
      result.path,
      result.displayName,
      alreadyIndexed: alreadyIndexed ? existingAlbum.imageCount : 0,
      imagePaths: result.imagePaths,
      isUpdate: alreadyIndexed,
      onDone: () => albumManager.reload(),
      onError: (error) {
        Toast.showMessage(context.l10n.indexingError(error));
        albumManager.reload();
      },
    );
  }

  /// Per-album "resume": starts now, or queues the album when another one is
  /// being indexed (it then starts automatically afterwards).
  Future<void> resumeAlbum(Album album, {BuildContext? context}) async {
    final path = album.albumPath;
    if (isIndexingAlbum(path) || isAlbumQueued(path)) return;
    if (isIndexing || _isPausing || _isLoadingAlbum) {
      _queuedAlbumPaths.add(path);
      notifyListeners();
      if (context != null && context.mounted) {
        Toast.showMessage(context.l10n.addedToQueue);
      }
      return;
    }
    await continueIndexing(album, context: context);
  }

  /// Per-album "pause": pauses the album being indexed (the next queued
  /// album then starts), or takes a waiting album out of the queue.
  Future<void> pauseAlbum(Album album) async {
    if (_queuedAlbumPaths.remove(album.albumPath)) {
      notifyListeners();
      return;
    }
    if (isIndexingAlbum(album.albumPath)) await pause();
  }

  String _albumLabel(Album album) =>
      album.displayName?.isNotEmpty == true
      ? album.displayName!
      : album.albumPath;

  bool _notificationsWarningShown = false;

  /// With notifications turned off, Android still runs the background
  /// service but hides its progress notification. Say so once per session,
  /// so a missing notification is not mistaken for indexing having stopped.
  Future<void> _warnIfNotificationsOff(BuildContext? context) async {
    if (_notificationsWarningShown || context == null) return;
    final status = await BackgroundIndexing.status();
    if (status == null || status.notificationsEnabled) return;
    if (!context.mounted) return;
    _notificationsWarningShown = true;
    Toast.showMessage(context.l10n.backgroundNotificationsOff);
  }

  void _startNextQueued() {
    if (_queuedAlbumPaths.isEmpty) return;
    Timer(const Duration(milliseconds: 300), () {
      if (isIndexing || _isPausing || _isLoadingAlbum) return;
      if (_queuedAlbumPaths.isEmpty) return;
      final path = _queuedAlbumPaths.removeAt(0);
      notifyListeners();
      final album = albumManager.albums.value
          .where((item) => item.albumPath == path)
          .firstOrNull;
      if (album == null) {
        _startNextQueued();
        return;
      }
      unawaited(continueIndexing(album));
    });
  }

  /// Album card action: resumes an interrupted index, or adds new photos to
  /// a complete one.
  Future<void> continueIndexing(Album album, {BuildContext? context}) async {
    if (isMobile &&
        album.isIndexComplete &&
        !isAlbumPaused(album.albumPath)) {
      await updateMobileAlbum(album, context: context);
      return;
    }
    await _resumeAlbum(album, context: context);
  }

  /// Adds the photos that appeared in a complete mobile album since its last
  /// index. Only those photos are listed and encoded, so a new photo is in
  /// the index within seconds even in a 50,000-photo album. Falls back to a
  /// full resynchronisation when photos were removed or the album was not
  /// complete. Completes when indexing has finished.
  Future<void> updateMobileAlbum(Album album, {BuildContext? context}) async {
    if (isIndexing || _isPausing || _isLoadingAlbum) return;
    final count = await mobileAlbumAssetCount(album.albumPath);
    if (count != null &&
        album.isIndexComplete &&
        count >= album.totalImageCount) {
      List<String>? changed;
      _isLoadingAlbum = true;
      // Started now (usually from the foreground): Android does not allow
      // starting it later if the user has left the app meanwhile.
      unawaited(BackgroundIndexing.start(_albumLabel(album)));
      try {
        changed = await loadMobileAlbumChangesSince(
          album.albumPath,
          // A margin covers clock rounding and photos saved during the run.
          DateTime.fromMillisecondsSinceEpoch((album.indexedAt - 300) * 1000),
        );
      } finally {
        _isLoadingAlbum = false;
        // Delayed stop, cancelled if indexing starts right after.
        if (!isIndexing) BackgroundIndexing.stop();
      }
      if (changed != null && changed.isNotEmpty) {
        // Drop photos already indexed or already known to fail (the date
        // window overlaps the previous run on purpose).
        final indexed = api.getIndexedPaths(album.id);
        final failed = api.getFailedImages(album.id);
        changed = changed
            .where(
              (path) => !indexed.contains(path) && !failed.containsKey(path),
            )
            .toList();
      }
      if (changed != null && changed.isNotEmpty) {
        final newPhotos = changed;
        await _runAndWait(
          (onDone, onError) => startIndexing(
            album.albumPath,
            album.displayName ?? album.albumPath,
            alreadyIndexed: album.imageCount,
            imagePaths: newPhotos,
            isUpdate: true,
            incremental: true,
            onDone: onDone,
            onError: onError,
          ),
        );
        return;
      }
      // Nothing new and no photo removed: already up to date. (A count above
      // the total can also come from photos without a readable file, which a
      // full resync would not fix either.)
      if (changed != null) {
        await albumManager.reload();
        return;
      }
    }
    if (context != null && !context.mounted) context = null;
    await _resumeAlbum(album, context: context);
  }

  Future<void> _runMobileUpdates(
    List<String> albumPaths,
    VoidCallback? onDone,
  ) async {
    for (final path in albumPaths) {
      final album = albumManager.albums.value
          .where((item) => item.albumPath == path)
          .firstOrNull;
      if (album == null) continue;
      if (album.isIndexComplete && !isAlbumPaused(path)) {
        await updateMobileAlbum(album);
      } else {
        await _resumeAlbum(album);
      }
    }
    onDone?.call();
  }

  /// Starts an indexing task through [start] and completes when it ends.
  Future<void> _runAndWait(
    void Function(VoidCallback onDone, void Function(Object) onError) start,
  ) {
    final done = Completer<void>();
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    start(finish, (_) => finish());
    if (!isIndexing) finish();
    return done.future;
  }

  /// Lists the whole album again and indexes everything still missing.
  Future<void> _resumeAlbum(Album album, {BuildContext? context}) async {
    if (isIndexing || _isPausing || _isLoadingAlbum) return;
    PathSelectionResult? selection;
    if (isMobile) {
      _isLoadingAlbum = true;
      unawaited(BackgroundIndexing.start(_albumLabel(album)));
      unawaited(_warnIfNotificationsOff(context));
      try {
        selection = await loadMobileAlbum(
          album.albumPath,
          context: context != null && context.mounted ? context : null,
        );
      } finally {
        _isLoadingAlbum = false;
        if (!isIndexing) BackgroundIndexing.stop();
      }
      if (selection == null) {
        if (context != null && context.mounted) {
          Toast.showMessage(context.l10n.albumUnavailableReAdd);
        }
        return;
      }
    }
    await _runAndWait(
      (onDone, onError) => startIndexing(
        album.albumPath,
        selection?.displayName ?? album.albumPath,
        alreadyIndexed: album.imageCount,
        imagePaths: selection?.imagePaths,
        isUpdate: true,
        onDone: () {
          albumManager.reload();
          onDone();
        },
        onError: (error) {
          if (context != null && context.mounted) {
            Toast.showMessage(context.l10n.indexingError(error));
          }
          albumManager.reload();
          onError(error);
        },
      ),
    );
  }

  Future<void> indexRecommendedAndroidAlbum({BuildContext? context}) async {
    final selection = await loadRecommendedAndroidAlbum();
    if (selection == null) {
      if (context != null && context.mounted) {
        Toast.showMessage(context.l10n.dcimNotFound);
      }
      return;
    }
    startIndexing(
      selection.path,
      selection.displayName,
      imagePaths: selection.imagePaths,
      onDone: () => albumManager.reload(),
      onError: (error) {
        if (context != null && context.mounted) {
          Toast.showMessage(context.l10n.indexingError(error));
        }
        albumManager.reload();
      },
    );
  }

  Future<void> pauseIndexing(BuildContext context) => pause();

  /// Stops an active task touching [album], then removes its persisted index.
  Future<void> deleteAlbum(Album album) async {
    if (isIndexingAlbum(album.albumPath)) {
      await pause(refreshUpdates: false);
    }
    await api.deleteAlbum(albumId: album.id);
    _errorsByAlbum.remove(album.albumPath);
    _failuresByAlbum.remove(album.albumPath);
    if (_errorsByAlbum.isEmpty) lastIndexingError = null;
    _pausedAlbumPaths.remove(album.albumPath);
    _queuedAlbumPaths.remove(album.albumPath);
    await albumManager.reload();
    if (!isIndexing) {
      await checkForUpdates(showToast: false);
    }
  }

  void setIndexingStatusUpToDate() {
    _upToDateResetTimer?.cancel();
    albumUpdateStatus = .upToDate;
    pendingUpdateCount = 0;
    updateAvailableAlbumPaths = const {};
    pendingUpdateCountsByAlbum = const {};
    notifyListeners();
    _upToDateResetTimer = Timer(const Duration(seconds: 5), () {
      if (albumUpdateStatus != .upToDate) {
        return;
      }
      albumUpdateStatus = .idle;
      notifyListeners();
    });
  }
}
