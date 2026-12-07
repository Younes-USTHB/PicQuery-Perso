import 'package:flutter/foundation.dart';
import 'package:picquery_app/src/utils/app_data_dir.dart';
import 'package:picquery_app/src/engine/api.dart';
import 'package:picquery_app/src/stores/settings_store.dart';
import 'package:picquery_app/src/utils/models_config.dart';
import 'package:picquery_app/src/utils/index_backup.dart';

enum StartupStage {
  database,
  clipAssets,
  clipLoading,
  translationAssets,
  translationLoading,
}

class StartupProgress {
  const StartupProgress(this.stage, {this.completed = 0, this.total = 0});

  final StartupStage stage;
  final int completed;
  final int total;
}

typedef AppInitializer = Future<void> Function(
  ValueChanged<StartupProgress> onProgress,
);

/// Sequential preparation limits peak memory and prevents searches or automatic
/// indexing from racing model initialization.
Future<void> initializeApp(ValueChanged<StartupProgress> onProgress) async {
  onProgress(const StartupProgress(StartupStage.database));
  final appDir = await appDataDirectory();
  final dbPath = '${appDir.path}/picquery_v2.db';
  await IndexBackup.applyPendingImport(dbPath);
  await initDb(dbPath: dbPath);
  setComputeBackend(
    ComputeBackend.values
            .where((b) => b.name == SettingsStore.getComputeBackend())
            .firstOrNull ??
        ComputeBackend.auto,
  );
  await initClipModels(
    onProgress: (completed, total) => onProgress(
      StartupProgress(
        StartupStage.clipAssets,
        completed: completed,
        total: total,
      ),
    ),
    onLoading: () =>
        onProgress(const StartupProgress(StartupStage.clipLoading)),
  );
  await initTranslationModel(
    onProgress: (completed, total) => onProgress(
      StartupProgress(
        StartupStage.translationAssets,
        completed: completed,
        total: total,
      ),
    ),
    onLoading: () =>
        onProgress(const StartupProgress(StartupStage.translationLoading)),
  );
}
