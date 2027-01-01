// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/stack.dart';
import 'process_runner.dart';

/// Ollama's local models: listed with `ollama list`, removed one at a time
/// with `ollama rm <name>`.
///
/// Models share content-addressed blobs, so only Ollama knows which files are
/// safe to remove. Nothing here deletes a file.

/// One row of `ollama list`.
typedef OllamaModel = ({
  String name,
  String id,
  int sizeBytes,
  String modified,
});

const CleanCommand kListOllamaModels = CleanCommand('ollama', ['list']);

final RegExp _row = RegExp(
  r'^(\S+)\s+([0-9a-f]{12,64})\s+(\d+(?:\.\d+)?)\s*([KMGT]?B)\s+(\S.*?)\s*$',
);

/// Letters, digits and `. _ : -` only, never starting with a `-`. Refuses
/// whitespace, path separators and everything a shell treats specially (the
/// Windows runner goes through one).
final RegExp _safeName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:-]*$');

bool isSafeOllamaName(String name) => _safeName.hasMatch(name);

/// The models in the output of `ollama list`. The header, blank lines, rows
/// that don't parse (cloud models have no size) and unsafe names are dropped.
List<OllamaModel> parseOllamaList(String output) {
  const units = {
    'B': 1,
    'KB': 1000,
    'MB': 1000 * 1000,
    'GB': 1000 * 1000 * 1000,
    'TB': 1000 * 1000 * 1000 * 1000,
  };
  return [
    for (final line in const LineSplitter().convert(output))
      if (_row.firstMatch(line) case final m? when isSafeOllamaName(m[1]!))
        (
          name: m[1]!,
          id: m[2]!,
          sizeBytes: (double.parse(m[3]!) * units[m[4]!]!).round(),
          modified: m[5]!,
        ),
  ];
}

/// Where Ollama keeps its models: `OLLAMA_MODELS`, else `.ollama/models` in
/// the home directory. For display and for measuring, never for deleting.
String ollamaModelsPath(String home, {Map<String, String>? environment}) {
  final custom = (environment ?? Platform.environment)['OLLAMA_MODELS'];
  return custom != null && custom.trim().isNotEmpty
      ? custom.trim()
      : p.join(home, '.ollama', 'models');
}

Future<ProcessOutcome> _list(ProcessRunner runner) => runner.run(
  kListOllamaModels,
  workingDirectory: Directory.systemTemp.path,
  timeout: const Duration(seconds: 30),
);

/// The installed models, or `notRunning` when Ollama can't be reached.
Future<({List<OllamaModel> models, bool notRunning})> listOllamaModels(
  ProcessRunner runner,
) async {
  final result = await _list(runner);
  return result.succeeded
      ? (models: parseOllamaList(result.stdout), notRunning: false)
      : (models: const <OllamaModel>[], notRunning: true);
}

/// Runs `ollama rm <name>`, then lists the models again: only a model that is
/// really gone counts as removed.
Future<({bool succeeded, bool timedOut, String? message})> removeOllamaModel(
  ProcessRunner runner,
  String name,
  Duration timeout,
) async {
  if (!isSafeOllamaName(name)) {
    return (
      succeeded: false,
      timedOut: false,
      message: 'Refused an unsafe model name.',
    );
  }
  final removal = await runner.run(
    CleanCommand('ollama', ['rm', name]),
    workingDirectory: Directory.systemTemp.path,
    timeout: timeout,
  );
  final after = await _list(runner);

  if (after.succeeded &&
      !parseOllamaList(after.stdout).any((m) => m.name == name)) {
    return (succeeded: true, timedOut: false, message: null);
  }
  return (
    succeeded: false,
    timedOut: removal.timedOut,
    message: [
      after.succeeded
          ? 'Still installed: $name.'
          : 'Could not confirm that $name was removed.',
      for (final error in {removal.stderr.trim(), after.stderr.trim()})
        if (error.isNotEmpty) error,
    ].join('\n'),
  );
}
