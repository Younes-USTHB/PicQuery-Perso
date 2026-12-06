import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:picquery_app/src/engine/db.dart';
import 'package:picquery_app/src/managers/indexing_manager.dart';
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
    final dir = await getApplicationDocumentsDirectory();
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
      Toast.showMessage('Mets l\'indexation en pause avant d\'exporter.');
      return;
    }
    try {
      final tmp = await getTemporaryDirectory();
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      final out = File('${tmp.path}/picquery-index-$stamp.db');
      if (await out.exists()) await out.delete();
      Db.instance.exportTo(out.path);
      if (!context.mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(out.path)],
          subject: 'Index PicQuery',
          sharePositionOrigin:
              box == null ? null : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (error) {
      Toast.showMessage('Échec de l\'export : $error');
    }
  }

  static Future<void> importIndex(BuildContext context) async {
    if (indexingManager.isIndexing) {
      Toast.showMessage('Mets l\'indexation en pause avant d\'importer.');
      return;
    }
    final picked = await FilePicker.pickFile(
      type: FileType.any,
      dialogTitle: 'Choisir un index PicQuery (.db)',
    );
    final path = picked?.path;
    if (path == null) return;

    try {
      final source = File(path);
      final header = await source.openRead(0, 16).first;
      if (String.fromCharCodes(header.take(15)) != 'SQLite format 3') {
        Toast.showMessage('Ce fichier n\'est pas un index PicQuery.');
        return;
      }
      await source.copy((await _pendingImportFile()).path);
    } catch (error) {
      Toast.showMessage('Échec de l\'import : $error');
      return;
    }

    if (!context.mounted) return;
    final restart = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Index prêt à être importé'),
        content: const Text(
          'L\'index actuel sera remplacé au prochain démarrage. '
          'Ensuite, les photos déjà indexées seront ignorées et seules les '
          'nouvelles seront ajoutées. Fermer l\'appli maintenant ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Plus tard'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
    if (restart == true) exit(0);
  }
}
