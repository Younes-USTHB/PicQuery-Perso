import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:picquery_app/src/managers/search_manager.dart';
import 'package:picquery_app/src/utils/localization.dart';

/// Asks for a number of search results between
/// [SearchManager.minResultLimit] and [SearchManager.maxResultLimit].
/// Returns null when cancelled.
Future<int?> showResultCountDialog(BuildContext context, int current) {
  return showDialog<int>(
    context: context,
    builder: (_) => _ResultCountDialog(initial: current),
  );
}

class _ResultCountDialog extends StatefulWidget {
  const _ResultCountDialog({required this.initial});

  final int initial;

  @override
  State<_ResultCountDialog> createState() => _ResultCountDialogState();
}

class _ResultCountDialogState extends State<_ResultCountDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: '${widget.initial}',
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = int.tryParse(_controller.text.trim());
    if (value == null ||
        value < SearchManager.minResultLimit ||
        value > SearchManager.maxResultLimit) {
      setState(
        () => _error = context.l10n.resultCountRange(
          SearchManager.minResultLimit,
          SearchManager.maxResultLimit,
        ),
      );
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.l10n.searchResultCount),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          helperText: context.l10n.resultCountRange(
            SearchManager.minResultLimit,
            SearchManager.maxResultLimit,
          ),
          errorText: _error,
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(MaterialLocalizations.of(context).okButtonLabel),
        ),
      ],
    );
  }
}
