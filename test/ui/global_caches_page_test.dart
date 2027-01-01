// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kruftle/l10n/app_localizations.dart';
import 'package:kruftle/src/core/clean/global_caches.dart';
import 'package:kruftle/src/core/models/clean.dart';
import 'package:kruftle/src/core/models/stack.dart';
import 'package:kruftle/src/ui/global_caches_page.dart';
import 'package:kruftle/src/ui/localizations.dart';
import 'package:kruftle/src/ui/state/app_state.dart';
import 'package:kruftle/src/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The global cache screen's ordering.
///
/// The list exists to answer "what is worth emptying", and the survey returns
/// caches in registry order, which says nothing about size. The ordering is
/// therefore the value of the screen, and it is a pure function so it can be
/// asserted here — the screen itself surveys the real home directory, which is
/// not something a unit test should be driving.
void main() {
  GlobalCacheTarget target(String name, int? bytes) => GlobalCacheTarget(
    cache: GlobalCache(
      id: StackId.custom,
      displayName: name,
      description: 'test cache',
      relativePaths: const ['x'],
    ),
    paths: const ['/home/dev/x'],
    toolAvailable: false,
    sizeBytes: bytes,
  );

  group('ordering', () {
    final unsorted = [
      target('small', 10),
      target('huge', 9000),
      target('middling', 500),
    ];

    List<String> names(List<GlobalCacheTarget> ordered) =>
        ordered.map((t) => t.cache.displayName).toList();

    test('largest first is the default the screen opens on', () {
      expect(names(orderCaches(unsorted, CacheOrder.largestFirst)), [
        'huge',
        'middling',
        'small',
      ]);
    });

    test('smallest first reverses it', () {
      expect(names(orderCaches(unsorted, CacheOrder.smallestFirst)), [
        'small',
        'middling',
        'huge',
      ]);
    });

    test('a cache still being measured waits at the bottom', () {
      // Not sorted as zero: it would sit at the top under "smallest first" and
      // then jump the moment its real size arrived, moving the row out from
      // under a cursor that was about to tick it.
      final pending = [target('unmeasured', null), ...unsorted];
      for (final order in CacheOrder.values) {
        expect(names(orderCaches(pending, order)).last, 'unmeasured');
      }
    });

    test('equal sizes keep a stable order rather than shuffling', () {
      final tied = [target('a', 100), target('b', 100), target('c', 100)];
      expect(names(orderCaches(tied, CacheOrder.largestFirst)), [
        'a',
        'b',
        'c',
      ]);
    });

    test('an empty survey is not a special case', () {
      expect(orderCaches(const [], CacheOrder.largestFirst), isEmpty);
    });
  });

  testWidgets('Ollama models start unchecked, one is picked at a time, and a '
      'failed removal stays on screen', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final support = Directory.systemTemp.createTempSync('kruftle_caches');
    addTearDown(() => support.deleteSync(recursive: true));

    final cleaner = _FakeCleaner();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          appSupportDirectoryProvider.overrideWithValue(support.path),
        ],
        child: MaterialApp(
          theme: KruftleTheme.light(),
          localizationsDelegates: kLocalizationsDelegates,
          supportedLocales: L.supportedLocales,
          home: GlobalCachesPage(cleaner: cleaner),
        ),
      ),
    );
    await tester.pumpAndSettle();

    List<bool?> ticks() => tester
        .widgetList<Checkbox>(find.byType(Checkbox))
        .map((c) => c.value)
        .toList();
    expect(ticks(), [false, false]);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(ticks(), [true, false]);

    await tester.tap(find.text('Empty selected'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Empty them'));
    await tester.pumpAndSettle();

    expect(cleaner.cleaned, ['gemma4:latest']);
    expect(find.textContaining('Still installed'), findsOneWidget);
    expect(ticks(), [false, false]);
  });
}

class _FakeCleaner extends GlobalCacheCleaner {
  final cleaned = <String?>[];

  static final _ollama = kGlobalCaches.firstWhere((c) => c.perModel);

  @override
  Future<List<GlobalCacheTarget>> survey({
    String? home,
    bool? windows,
    bool? macOS,
  }) async => [
    for (final (name, bytes) in [('gemma4:latest', 9), ('llama3.2:3b', 2)])
      GlobalCacheTarget(
        cache: _ollama,
        paths: const [],
        toolAvailable: true,
        sizeBytes: bytes,
        model: name,
      ),
  ];

  @override
  Future<List<GlobalCacheTarget>> measure(
    List<GlobalCacheTarget> targets, {
    void Function(GlobalCacheTarget)? onMeasured,
  }) async => targets;

  @override
  Future<List<GlobalCacheOutcome>> clean(
    List<GlobalCacheTarget> targets, {
    String? home,
    bool? windows,
  }) async {
    cleaned.addAll(targets.map((t) => t.model));
    return [
      for (final target in targets)
        GlobalCacheOutcome(
          cache: target.cache,
          model: target.model,
          status: StepStatus.failed,
          bytesFreed: 0,
          message: 'Still installed: ${target.model}.',
        ),
    ];
  }
}
