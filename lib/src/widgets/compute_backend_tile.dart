import 'package:flutter/material.dart';
import 'package:picquery_app/src/engine/api.dart';
import 'package:picquery_app/src/stores/settings_store.dart';
import 'package:picquery_app/src/utils/localization.dart';
import 'package:picquery_app/src/utils/toast_helper.dart';

/// Settings row to choose where the image model runs (computers only).
/// The choice is applied when the models are loaded, i.e. at next startup.
class ComputeBackendTile extends StatefulWidget {
  const ComputeBackendTile({super.key});

  @override
  State<ComputeBackendTile> createState() => _ComputeBackendTileState();
}

class _ComputeBackendTileState extends State<ComputeBackendTile> {
  late ComputeBackend _value =
      ComputeBackend.values
          .where((b) => b.name == SettingsStore.getComputeBackend())
          .firstOrNull ??
      ComputeBackend.auto;

  String _label(BuildContext context, ComputeBackend backend) =>
      switch (backend) {
        ComputeBackend.auto => context.l10n.computeBackendAuto,
        ComputeBackend.cpu => context.l10n.computeBackendCpu,
        ComputeBackend.gpu => context.l10n.computeBackendGpu,
      };

  @override
  Widget build(BuildContext context) {
    final providers = activeComputeProviders();
    return ListTile(
      leading: const Icon(Icons.memory_rounded),
      title: Text(context.l10n.computeBackend),
      subtitle: Text(
        context.l10n.computeBackendCurrent(
          providers.isEmpty ? '—' : providers,
        ),
      ),
      trailing: DropdownButton<ComputeBackend>(
        value: _value,
        underline: const SizedBox.shrink(),
        onChanged: (backend) async {
          if (backend == null || backend == _value) return;
          setState(() => _value = backend);
          await SettingsStore.setComputeBackend(backend.name);
          if (context.mounted) {
            Toast.showMessage(context.l10n.restartToApply);
          }
        },
        items: [
          for (final backend in ComputeBackend.values)
            DropdownMenuItem(
              value: backend,
              child: Text(_label(context, backend)),
            ),
        ],
      ),
    );
  }
}
