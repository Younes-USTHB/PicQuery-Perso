import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:picquery_app/src/utils/app_data_dir.dart';
import 'package:picquery_app/src/engine/db.dart';
import 'package:picquery_app/src/managers/indexing_manager.dart';
import 'package:picquery_app/src/utils/localization.dart';
import 'package:picquery_app/src/utils/toast_helper.dart';
import 'package:share_plus/share_plus.dart';

/// Export the index to a file the user keeps (Drive, Files, Downloads…) and
/// import it back, e.g. after reinstalling the app.
///
/// The index stores each photo's path and modification time, so after an
/// import the normal "update index" pass only processes photos that are new
/// or changed and drops the ones that were deleted.
class IndexBackup {
  static const _dbName = 'picquery_v2.db';

  static Future<File> _pendingImportFile() async {
    final dir = await appDataDirectory();
    return File('${dir.path}/$_dbName.import');
  }

  /// Called at startup, before the database is opened: if an import was
  /// staged, it replaces the current index.
  static Future<void> applyPendingImport(String dbPath) async {
    final pending = await _pendingImportFile();
    if (!await pending.exists()) return;
    for (final suffix in ['', '-wal', '-shm']) {
      final f = File('$dbPath$suffix');
      if (await f.exists()) await f.delete();
    }
    await pending.rename(dbPath);
  }

  static Future<void> exportIndex(BuildContext context) async {
    if (indexingManager.isIndexing) {
      Toast.showMessage(context.l10n.pauseIndexingFirst);
      return;
    }
    try {
      final tmp = await getTemporaryDirectory();
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      final out = File('${tmp.path}/picquery-index-$stamp.db');
      if (await out.exists()) await out.delete();
      Db.instance.exportTo(out.path);
      if (!context.mounted) return;
      if (!Platform.isAndroid && !Platform.isIOS) {
        // On a computer: choose a folder and save the file there.
        final folder = await FilePicker.getDirectoryPath(
          dialogTitle: context.l10n.exportIndex,
        );
        if (folder == null) return;
        final name = out.uri.pathSegments.last;
        final dest = File('$folder${Platform.pathSeparator}$name');
        await out.copy(dest.path);
        await out.delete();
        Toast.showMessage(dest.path);
        return;
      }
      final box = context.findRenderObject() as RenderBox?;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(out.path)],
          subject: context.l10n.indexExportSubject,
          sharePositionOrigin:
              box == null ? null : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (error) {
      if (context.mounted) {
        Toast.showMessage(context.l10n.exportIndexFailed(error));
      }
    }
  }

  static Future<void> importIndex(BuildContext context) async {
    if (indexingManager.isIndexing) {
      Toast.showMessage(context.l10n.pauseIndexingFirst);
      return;
    }
    final picked = await FilePicker.pickFile(
      type: FileType.any,
      dialogTitle: context.l10n.chooseIndexFile,
    );
    if (!context.mounted) return;
    final path = picked?.path;
    if (path == null) return;

    try {
      final source = File(path);
      final header = await source.openRead(0, 16).first;
      if (String.fromCharCodes(header.take(15)) != 'SQLite format 3') {
        if (context.mounted) Toast.showMessage(context.l10n.notAnIndexFile);
        return;
      }
      await source.copy((await _pendingImportFile()).path);
    } catch (error) {
      if (context.mounted) {
        Toast.showMessage(context.l10n.importIndexFailed(error));
      }
      return;
    }

    if (!context.mounted) return;
    final restart = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.importIndexReadyTitle),
        content: Text(context.l10n.importIndexReadyMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.importLater),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.closeApp),
          ),
        ],
      ),
    );
    if (restart == true) exit(0);
  }
}
