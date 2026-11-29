import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// A modal spinner with a line of text that can be updated while work runs.
///
/// The dialog cannot be dismissed: the work behind it is writing files, and a
/// half-finished write is worse than waiting two more seconds.
class ProgressDialog extends StatelessWidget {
  const ProgressDialog({super.key, required this.label});

  final ValueNotifier<String> label;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Dialog(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 18),
              Flexible(
                child: ValueListenableBuilder<String>(
                  valueListenable: label,
                  builder:
                      (BuildContext context, String value, Widget? child) =>
                          Text(
                            value,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Runs [action] behind [ProgressDialog], handing it a `report` callback that
/// updates the text as the work moves along.
Future<T> withProgress<T>(
  BuildContext context,
  Future<T> Function(void Function(String) report) action, {
  String initialLabel = 'Saving…',
}) async {
  final ValueNotifier<String> label = ValueNotifier<String>(initialLabel);
  final NavigatorState navigator = Navigator.of(context, rootNavigator: true);

  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => ProgressDialog(label: label),
    ),
  );

  try {
    return await action((String value) => label.value = value);
  } finally {
    if (navigator.canPop()) {
      navigator.pop();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => label.dispose());
  }
}

/// A dialog in the deck's own type, for the one-off confirmations the system
/// dialog does not fit.
Future<bool?> confirmDialog(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
}) {
  final ToraPalette p = ToraPalette.of(context);

  return showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      backgroundColor: p.surface,
      title: Text(title),
      content: Text(body, style: Theme.of(context).textTheme.bodyMedium),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
}
