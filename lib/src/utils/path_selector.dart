import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:picquery_app/src/utils/adaptive_display.dart';
import 'package:picquery_app/src/utils/color_scheme.dart';
import 'package:picquery_app/src/utils/background_indexing.dart';
import 'package:picquery_app/src/utils/localization.dart';

class PathSelectionResult {
  final String path;
  final String displayName;
  final List<String>? imagePaths;

  const PathSelectionResult({
    required this.path,
    required this.displayName,
    this.imagePaths,
  });
}

Future<PathSelectionResult?> pickIndexPathToIndex(BuildContext context) async {
  if (isMobile) {
    return _pickAlbumOnMobile(context);
  } else {
    return _pickAlbumOnDesktop(context);
  }
}

Future<PathSelectionResult?> _pickAlbumOnMobile(BuildContext context) async {
  final PermissionState permission =
      await PhotoManager.requestPermissionExtend();

  if (!permission.isAuth) {
    if (context.mounted) {
      _showPermissionDenied(context);
    }
    return null;
  }

  final List<AssetPathEntity> albums = await PhotoManager.getAssetPathList(
    type: RequestType.image,
    hasAll: true,
  );

  if (albums.isEmpty) {
    if (context.mounted) {
      _showNoAlbums(context);
    }
    return null;
  }

  if (!context.mounted) return null;

  final selectedAlbum = await showModalBottomSheet<AssetPathEntity>(
    context: context,
    isScrollControlled: true,
    builder: (dialogContext) => _AlbumGridBottomSheet(albums: albums),
  );

  if (selectedAlbum == null || !context.mounted) {
    return null;
  }

  final List<String> imagePaths = await _withProgressDialog(
    context,
    (progress) => _collectImagePaths(selectedAlbum, progress: progress),
  );

  if (imagePaths.isEmpty) {
    if (context.mounted) {
      _showNoImages(context);
    }
    return null;
  }

  return PathSelectionResult(
    path: selectedAlbum.id,
    displayName: selectedAlbum.name,
    imagePaths: imagePaths,
  );
}

/// Loads an album again by its stable PhotoManager id, so an interrupted
/// mobile index can continue without asking the user to select it again.
///
/// With a [context], a progress dialog is shown while the photos are listed.
Future<PathSelectionResult?> loadMobileAlbum(
  String albumId, {
  BuildContext? context,
}) async {
  final album = await _findMobileAlbum(albumId);
  if (album == null) return null;
  if (context == null || !context.mounted) return _albumToSelection(album);
  final imagePaths = await _withProgressDialog(
    context,
    (progress) => _collectImagePaths(album, progress: progress),
  );
  if (imagePaths.isEmpty) return null;
  return PathSelectionResult(
    path: album.id,
    displayName: album.name,
    imagePaths: imagePaths,
  );
}

/// Paths of the photos of a mobile album added or modified since [since].
/// Only those photos are listed, so this stays fast on huge albums.
/// Returns null when the photo permission is missing.
Future<List<String>?> loadMobileAlbumChangesSince(
  String albumId,
  DateTime since,
) async {
  final permission = await PhotoManager.requestPermissionExtend();
  if (!permission.isAuth) return null;
  final filter = FilterOptionGroup(
    createTimeCond: DateTimeCond.def().copyWith(ignore: true),
    updateTimeCond: DateTimeCond(
      min: since,
      max: DateTime.now().add(const Duration(days: 1)),
    ),
  );
  final albums = await PhotoManager.getAssetPathList(
    type: RequestType.image,
    hasAll: true,
    filterOption: filter,
  );
  // An album with no recent photo is simply not listed.
  final album = albums.where((item) => item.id == albumId).firstOrNull;
  if (album == null) return const <String>[];
  return _collectImagePaths(album);
}

/// Number of photos currently in a mobile album, without listing them.
/// Cheap enough to run after every pause and at startup.
Future<int?> mobileAlbumAssetCount(String albumId) async {
  final album = await _findMobileAlbum(albumId);
  return album?.assetCountAsync;
}

Future<AssetPathEntity?> _findMobileAlbum(String albumId) async {
  final permission = await PhotoManager.requestPermissionExtend();
  if (!permission.isAuth) return null;
  final albums = await PhotoManager.getAssetPathList(
    type: RequestType.image,
    hasAll: true,
  );
  return albums.where((item) => item.id == albumId).firstOrNull;
}

/// Finds the Android DCIM album (usually named DCIM or Camera) and loads it.
Future<PathSelectionResult?> loadRecommendedAndroidAlbum() async {
  final permission = await PhotoManager.requestPermissionExtend();
  if (!permission.isAuth) return null;
  final albums = await PhotoManager.getAssetPathList(
    type: RequestType.image,
    hasAll: true,
  );
  final album = albums.where((item) {
    final name = item.name.toLowerCase();
    return name == 'dcim' || name.contains('dcim') || name == 'camera';
  }).firstOrNull;
  return album == null ? null : _albumToSelection(album);
}

Future<PathSelectionResult?> _albumToSelection(
  AssetPathEntity selectedAlbum,
) async {
  final imagePaths = await _collectImagePaths(selectedAlbum);
  if (imagePaths.isEmpty) return null;
  return PathSelectionResult(
    path: selectedAlbum.id,
    displayName: selectedAlbum.name,
    imagePaths: imagePaths,
  );
}

/// Assets are fetched in pages so a huge album never travels through the
/// platform channel in one message, and the UI gets regular frames.
const _kAssetPageSize = 1000;

/// Root of Android's primary shared storage, which MediaStore's
/// RELATIVE_PATH is relative to.
const _kAndroidPrimaryStorage = '/storage/emulated/0/';

/// Lists the file paths of an album's photos.
///
/// Large albums (tens of thousands of photos) used to take many minutes here,
/// because the original file of every photo was requested from the platform
/// one by one. On Android the path is now rebuilt from the RELATIVE_PATH and
/// display name that each asset already carries; the per-photo platform call
/// is only a fallback (for example for photos on an SD card).
Future<List<String>> _collectImagePaths(
  AssetPathEntity album, {
  ValueNotifier<(int, int)>? progress,
}) async {
  final count = await album.assetCountAsync;
  progress?.value = (0, count);
  final paths = <String>[];
  for (var start = 0; start < count; start += _kAssetPageSize) {
    final end = start + _kAssetPageSize > count
        ? count
        : start + _kAssetPageSize;
    final assets = await album.getAssetListRange(start: start, end: end);
    for (final asset in assets) {
      final path = await _assetFilePath(asset);
      if (path != null) paths.add(path);
    }
    progress?.value = (end, count);
    // Let the progress dialog repaint between pages.
    await Future<void>.delayed(Duration.zero);
  }
  return paths;
}

Future<String?> _assetFilePath(AssetEntity asset) async {
  if (Platform.isAndroid) {
    final relative = asset.relativePath;
    final name = asset.title;
    if (relative != null &&
        relative.isNotEmpty &&
        name != null &&
        name.isNotEmpty) {
      final dir = relative.startsWith('/')
          ? relative
          : '$_kAndroidPrimaryStorage$relative';
      final candidate = dir.endsWith('/') ? '$dir$name' : '$dir/$name';
      if (File(candidate).existsSync()) return candidate;
    }
  }
  final file = await asset.originFile;
  if (file != null && await file.exists()) return file.path;
  return null;
}

/// Shows a non-dismissible dialog with a progress bar while [task] runs.
Future<T> _withProgressDialog<T>(
  BuildContext context,
  Future<T> Function(ValueNotifier<(int, int)> progress) task,
) async {
  final progress = ValueNotifier<(int, int)>((0, 0));
  final navigator = Navigator.of(context, rootNavigator: true);
  final l10n = context.l10n;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: ValueListenableBuilder<(int, int)>(
          valueListenable: progress,
          builder: (_, value, _) {
            final (done, total) = value;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.preparingAlbum(done, total)),
                const SizedBox(height: 16),
                LinearProgressIndicator(
                  value: total == 0 ? null : done / total,
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
  // Make sure the dialog route is on the stack before it can be popped.
  await WidgetsBinding.instance.endOfFrame;
  // Keep the app alive if the user leaves during a long album load. The stop
  // is delayed and cancelled when indexing starts right after.
  unawaited(BackgroundIndexing.start(''));
  try {
    return await task(progress);
  } finally {
    navigator.pop();
    BackgroundIndexing.stop();
  }
}

Future<PathSelectionResult?> _pickAlbumOnDesktop(BuildContext context) async {
  final result = await FilePicker.getDirectoryPath(
    dialogTitle: context.l10n.selectAlbumToIndex,
  );

  if (result == null) {
    return null;
  }

  return PathSelectionResult(
    path: result,
    displayName: result.split(Platform.pathSeparator).last,
  );
}

void _showPermissionDenied(BuildContext context) {
  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.permissionDenied),
      content: Text(context.l10n.photoPermissionMessage),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.ok),
        ),
      ],
    ),
  );
}

void _showNoAlbums(BuildContext context) {
  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.noAlbumsFound),
      content: Text(context.l10n.noAlbumsMessage),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.ok),
        ),
      ],
    ),
  );
}

void _showNoImages(BuildContext context) {
  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.l10n.noImagesFound),
      content: Text(context.l10n.noImagesMessage),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.l10n.ok),
        ),
      ],
    ),
  );
}

class _AlbumGridBottomSheet extends StatelessWidget {
  final List<AssetPathEntity> albums;

  const _AlbumGridBottomSheet({required this.albums});

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final maxCrossAxisExtent = getAdaptiveMaxCrossAxisExtent(screenWidth);

    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.3,
      maxChildSize: 0.85,
      expand: false,
      builder: (context, scrollController) {
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    context.l10n.selectAlbum,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: GridView.builder(
                controller: scrollController,
                padding: const EdgeInsets.all(8),
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: maxCrossAxisExtent,
                  childAspectRatio: 1.0,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                itemCount: albums.length,
                itemBuilder: (context, index) {
                  final album = albums[index];
                  return _AlbumGridCell(
                    album: album,
                    onTap: () => Navigator.pop(context, album),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _AlbumGridCell extends StatefulWidget {
  final AssetPathEntity album;
  final VoidCallback onTap;

  const _AlbumGridCell({required this.album, required this.onTap});

  @override
  State<_AlbumGridCell> createState() => _AlbumGridCellState();
}

class _AlbumGridCellState extends State<_AlbumGridCell> {
  late final Future<Uint8List?> _cover = _loadCover();

  Future<Uint8List?> _loadCover() async {
    final assets = await widget.album.getAssetListRange(start: 0, end: 1);
    if (assets.isEmpty) return null;
    return assets.first.thumbnailDataWithSize(const ThumbnailSize.square(300));
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.hardEdge,
      child: InkWell(
        onTap: widget.onTap,
        child: Stack(
          fit: StackFit.expand,
          children: [
            FutureBuilder<Uint8List?>(
              future: _cover,
              builder: (context, snapshot) {
                final bytes = snapshot.data;
                if (bytes != null) {
                  return Image.memory(
                    bytes,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  );
                }
                return ColoredBox(
                  color: context.colors.surfaceContainerHighest,
                  child: snapshot.connectionState == ConnectionState.waiting
                      ? const Center(child: CircularProgressIndicator())
                      : Icon(
                          Icons.photo_album_outlined,
                          size: 48,
                          color: context.colors.primary,
                        ),
                );
              },
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(8, 18, 8, 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black87],
                  ),
                ),
                child: Text(
                  widget.album.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
