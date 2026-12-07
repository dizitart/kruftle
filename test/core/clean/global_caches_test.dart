// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kruftle/src/core/clean/global_caches.dart';
import 'package:kruftle/src/core/clean/process_runner.dart';
import 'package:kruftle/src/core/clean/safety.dart';
import 'package:kruftle/src/core/models/clean.dart';
import 'package:kruftle/src/core/models/stack.dart';
import 'package:kruftle/src/core/scan/sizer.dart';
import 'package:kruftle/src/core/scan/toolchain.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory home;

  setUp(() => home = Directory.systemTemp.createTempSync('kruftle_home'));
  tearDown(() => home.deleteSync(recursive: true));

  GlobalCache cacheNamed(String name) =>
      kGlobalCaches.firstWhere((c) => c.displayName == name);

  test('reports only paths that exist on this machine', () {
    Directory(p.join(home.path, '.cargo', 'registry'))
        .createSync(recursive: true);

    final resolved = cacheNamed('Cargo registry')
        .resolve(home: home.path, windows: false);

    expect(resolved, hasLength(1));
    expect(resolved.single, endsWith(p.join('.cargo', 'registry')));
  });

  test('reports nothing when the toolchain was never used here', () {
    expect(
      cacheNamed('Maven repository').resolve(home: home.path, windows: false),
      isEmpty,
    );
  });

  test('uses the Windows location where it differs', () {
    Directory(p.join(home.path, 'AppData', 'Local', 'npm-cache'))
        .createSync(recursive: true);
    Directory(p.join(home.path, '.npm', '_cacache'))
        .createSync(recursive: true);

    final npm = cacheNamed('npm cache');
    expect(
      npm.resolve(home: home.path, windows: true).single,
      contains('npm-cache'),
    );
    expect(
      npm.resolve(home: home.path, windows: false).single,
      contains('_cacache'),
    );
  });

  test('a cache with no home directory resolves to nothing, not a crash', () {
    expect(
      cacheNamed('Gradle').resolve(home: null, windows: false),
      isA<List<String>>(),
    );
  });

  group('checkGlobalCacheTarget', () {
    String make(String relative) {
      final dir = Directory(p.joinAll([home.path, ...relative.split('/')]))
        ..createSync(recursive: true);
      return dir.path;
    }

    test('permits a path the registry itself produced', () {
      final target = make('.cargo/registry');
      expect(
        checkGlobalCacheTarget(target, home: home.path, windows: false),
        isNull,
      );
    });

    test('refuses the home directory itself', () {
      expect(
        checkGlobalCacheTarget(home.path, home: home.path, windows: false),
        SafetyViolation.notAllowListed,
      );
    });

    test('refuses a toolchain directory the registry never names', () {
      // ~/.cargo holds the installed toolchain; only ~/.cargo/registry is ours.
      final target = make('.cargo');
      make('.cargo/registry');
      expect(
        checkGlobalCacheTarget(target, home: home.path, windows: false),
        SafetyViolation.notAllowListed,
      );
    });

    test('refuses anything outside the home directory', () {
      expect(
        checkGlobalCacheTarget('/etc', home: home.path, windows: false),
        SafetyViolation.notAllowListed,
      );
    });

    test('refuses a symlink even when the name is allow-listed', () {
      final elsewhere = Directory(p.join(home.path, 'elsewhere'))..createSync();
      Directory(p.join(home.path, '.cargo')).createSync(recursive: true);
      Link(p.join(home.path, '.cargo', 'registry')).createSync(elsewhere.path);

      expect(
        checkGlobalCacheTarget(
          p.join(home.path, '.cargo', 'registry'),
          home: home.path,
          windows: false,
        ),
        SafetyViolation.symlink,
      );
    });
  });

  group('GlobalCacheCleaner', () {
    void seed(String relative, int bytes) {
      final dir = Directory(p.joinAll([home.path, ...relative.split('/')]))
        ..createSync(recursive: true);
      File(p.join(dir.path, 'blob.bin'))
          .writeAsBytesSync(List.filled(bytes, 0));
    }

    test('surveys only caches that exist here', () async {
      seed('.cargo/registry', 512);

      final targets = await GlobalCacheCleaner(
        toolchain: ToolchainProbe(environment: const {}),
      ).survey(home: home.path, windows: false);

      expect(targets.map((t) => t.cache.displayName), ['Cargo registry']);
      expect(targets.single.paths, hasLength(1));
    });

    test('measures a cache across all of its directories', () async {
      seed('.cargo/registry', 400);
      seed('.cargo/git', 600);

      final cleaner = GlobalCacheCleaner(
        toolchain: ToolchainProbe(environment: const {}),
        sizer: Sizer(mode: SizeMode.apparent),
      );
      final measured = await cleaner.measure(
        await cleaner.survey(home: home.path, windows: false),
      );

      expect(measured.single.sizeBytes, 1000);
    });

    test('deletes a cache with no official command', () async {
      seed('Library/Developer/Xcode/DerivedData', 2048);

      final cleaner = GlobalCacheCleaner(
        toolchain: ToolchainProbe(environment: const {}),
        sizer: Sizer(mode: SizeMode.apparent),
      );
      final targets = await cleaner.survey(home: home.path, windows: false);
      final outcomes = await cleaner.clean(
        targets,
        home: home.path,
        windows: false,
      );

      expect(outcomes.single.status, StepStatus.success);
      expect(outcomes.single.bytesFreed, 2048);
      expect(
        Directory(p.join(home.path, 'Library/Developer/Xcode/DerivedData'))
            .existsSync(),
        isFalse,
      );
    });

    test('prefers the official command over deleting, and does not delete '
        'when it runs', () async {
      seed('go/pkg/mod', 4096);
      final runner = _RecordingRunner();

      final cleaner = GlobalCacheCleaner(
        runner: runner,
        toolchain: ToolchainProbe(environment: const {}),
        registry: [
          kGlobalCaches.firstWhere((c) => c.displayName == 'Go module cache'),
        ],
      );
      final targets = [
        GlobalCacheTarget(
          cache: cleaner.registry.single,
          paths: [p.join(home.path, 'go', 'pkg', 'mod')],
          toolAvailable: true,
        ),
      ];

      await cleaner.clean(targets, home: home.path, windows: false);

      expect(runner.commands.single.toString(), 'go clean -modcache -cache');
      expect(
        Directory(p.join(home.path, 'go', 'pkg', 'mod')).existsSync(),
        isTrue,
        reason: 'go clean owns those read-only files; we never delete them',
      );
    });

    test('falls back to deletion when the tool is not installed', () async {
      seed('.npm/_cacache', 1024);
      final runner = _RecordingRunner();

      final cleaner = GlobalCacheCleaner(
        runner: runner,
        toolchain: ToolchainProbe(environment: const {}),
        registry: [
          kGlobalCaches.firstWhere((c) => c.displayName == 'npm cache'),
        ],
        sizer: Sizer(mode: SizeMode.apparent),
      );
      final outcomes = await cleaner.clean(
        [
          GlobalCacheTarget(
            cache: cleaner.registry.single,
            paths: [p.join(home.path, '.npm', '_cacache')],
            toolAvailable: false,
          ),
        ],
        home: home.path,
        windows: false,
      );

      expect(runner.commands, isEmpty);
      expect(outcomes.single.bytesFreed, 1024);
    });
  });

  group('Xcode simulators (unavailable)', () {
    const dead1 = '11111111-2222-3333-4444-555555555555';
    const dead2 = 'AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE';
    const alive = '99999999-8888-7777-6666-555555555555';
    const listCommand = CleanCommand('xcrun', [
      'simctl',
      'list',
      'devices',
      'unavailable',
      '-j',
    ]);

    String simctlJson(List<String> udids) =>
        '''
{
  "devices" : {
    "com.apple.CoreSimulator.SimRuntime.iOS-16-4" : [
${udids.map((u) => '      {"udid" : "$u", "isAvailable" : false, '
            '"name" : "iPhone 14", "state" : "Shutdown"}').join(',\n')}
    ],
    "com.apple.CoreSimulator.SimRuntime.iOS-18-2" : []
  }
}
''';

    void seedDevice(String udid, int bytes) {
      final dir = Directory(
        p.joinAll([home.path, ...kSimulatorDevicesPath.split('/'), udid]),
      )..createSync(recursive: true);
      File(p.join(dir.path, 'device.plist'))
          .writeAsBytesSync(List.filled(bytes, 0));
    }

    // xcrun only has to be findable on PATH for the probe to count it.
    ToolchainProbe withXcrun() {
      final bin = Directory(p.join(home.path, 'bin'))..createSync();
      File(p.join(bin.path, 'xcrun')).createSync();
      return ToolchainProbe(environment: {'PATH': bin.path}, windows: false);
    }

    GlobalCacheCleaner cleanerWith(
      _RecordingRunner runner, {
      ToolchainProbe? toolchain,
    }) => GlobalCacheCleaner(
      runner: runner,
      toolchain: toolchain ?? withXcrun(),
      sizer: Sizer(mode: SizeMode.apparent),
      registry: [cacheNamed('Xcode simulators (unavailable)')],
    );

    test('is listed when simctl reports unavailable devices', () async {
      seedDevice(dead1, 100);
      final runner = _RecordingRunner(
        stdoutFor: {
          listCommand: simctlJson([dead1]),
        },
      );

      final targets = await cleanerWith(runner)
          .survey(home: home.path, windows: false, macOS: true);

      expect(targets.map((t) => t.cache.displayName), [
        'Xcode simulators (unavailable)',
      ]);
      expect(targets.single.toolAvailable, isTrue);
      expect(runner.commands, [listCommand]);
    });

    test('is hidden when simctl reports no unavailable devices', () async {
      seedDevice(alive, 100);
      final runner = _RecordingRunner(
        stdoutFor: {listCommand: simctlJson(const [])},
      );

      final targets = await cleanerWith(runner)
          .survey(home: home.path, windows: false, macOS: true);

      expect(targets, isEmpty);
    });

    test('is hidden when not on macOS, and simctl is never asked', () async {
      seedDevice(dead1, 100);
      final runner = _RecordingRunner(
        stdoutFor: {
          listCommand: simctlJson([dead1]),
        },
      );

      final targets = await cleanerWith(runner)
          .survey(home: home.path, windows: false, macOS: false);

      expect(targets, isEmpty);
      expect(runner.commands, isEmpty);
    });

    test('is hidden when xcrun is not on PATH', () async {
      seedDevice(dead1, 100);
      final runner = _RecordingRunner(
        stdoutFor: {
          listCommand: simctlJson([dead1]),
        },
      );

      final targets = await cleanerWith(
        runner,
        toolchain: ToolchainProbe(environment: const {}, windows: false),
      ).survey(home: home.path, windows: false, macOS: true);

      expect(targets, isEmpty);
      expect(runner.commands, isEmpty);
    });

    test('size sums only the unavailable simulators', () async {
      seedDevice(dead1, 300);
      seedDevice(dead2, 700);
      seedDevice(alive, 5000);
      final runner = _RecordingRunner(
        stdoutFor: {
          listCommand: simctlJson([dead1, dead2]),
        },
      );
      final cleaner = cleanerWith(runner);

      final measured = await cleaner.measure(
        await cleaner.survey(home: home.path, windows: false, macOS: true),
      );

      expect(measured.single.paths.map(p.basename), [dead1, dead2]);
      expect(measured.single.sizeBytes, 1000);
    });

    test('cleans with exactly xcrun simctl delete unavailable, and deletes '
        'nothing itself', () async {
      seedDevice(dead1, 300);
      final runner = _RecordingRunner(
        stdoutFor: {
          listCommand: simctlJson([dead1]),
        },
      );
      final cleaner = cleanerWith(runner);
      final targets = await cleaner.survey(
        home: home.path,
        windows: false,
        macOS: true,
      );
      runner.commands.clear();

      await cleaner.clean(targets, home: home.path, windows: false);

      expect(runner.commands, [
        const CleanCommand('xcrun', ['simctl', 'delete', 'unavailable']),
      ]);
      expect(
        Directory(
          p.joinAll([home.path, ...kSimulatorDevicesPath.split('/'), dead1]),
        ).existsSync(),
        isTrue,
        reason: 'only simctl removes simulators; the fake runner did nothing',
      );
    });

    test('is refused, never deleted by hand, when xcrun is missing', () async {
      seedDevice(dead1, 300);
      final runner = _RecordingRunner();
      final cleaner = cleanerWith(runner);
      final path = p.joinAll([
        home.path,
        ...kSimulatorDevicesPath.split('/'),
        dead1,
      ]);

      final outcomes = await cleaner.clean(
        [
          GlobalCacheTarget(
            cache: cleaner.registry.single,
            paths: [path],
            toolAvailable: false,
          ),
        ],
        home: home.path,
        windows: false,
      );

      expect(outcomes.single.status, StepStatus.refused);
      expect(runner.commands, isEmpty);
      expect(Directory(path).existsSync(), isTrue);
    });

    test('the delete gate never permits a simulator folder', () {
      seedDevice(dead1, 10);
      expect(
        checkGlobalCacheTarget(
          p.joinAll([home.path, ...kSimulatorDevicesPath.split('/'), dead1]),
          home: home.path,
          windows: false,
        ),
        SafetyViolation.notAllowListed,
      );
    });

    test('drops anything in the simctl output that is not a UDID', () {
      final udids = parseUnavailableSimulatorUdids(
        simctlJson([dead1, '../../..', 'not-a-udid']),
      );
      expect(udids, [dead1]);
      expect(parseUnavailableSimulatorUdids('not json'), isEmpty);
    });
  });

  group('Docker build cache', () {
    const dfCommand = CleanCommand('docker', [
      'system',
      'df',
      '--format',
      '{{json .}}',
    ]);

    String df(String reclaimable) =>
        '{"Active":"2","Reclaimable":"1GB (50%)","Size":"2GB",'
        '"TotalCount":"3","Type":"Images"}\n'
        '{"Active":"0","Reclaimable":"$reclaimable","Size":"13GB",'
        '"TotalCount":"40","Type":"Build Cache"}\n';

    ToolchainProbe withDocker() {
      final bin = Directory(p.join(home.path, 'bin'))..createSync();
      File(p.join(bin.path, 'docker')).createSync();
      return ToolchainProbe(environment: {'PATH': bin.path}, windows: false);
    }

    GlobalCacheCleaner cleanerWith(
      _RecordingRunner runner, {
      ToolchainProbe? toolchain,
    }) => GlobalCacheCleaner(
      runner: runner,
      toolchain: toolchain ?? withDocker(),
      sizer: Sizer(mode: SizeMode.apparent),
      registry: [cacheNamed('Docker build cache')],
    );

    group('parser', () {
      test('reads GB, MB, kB and 0B', () {
        expect(parseDockerBuildCacheBytes(df('12.3GB')), 12300000000);
        expect(parseDockerBuildCacheBytes(df('512MB')), 512000000);
        expect(parseDockerBuildCacheBytes(df('20.5kB')), 20500);
        expect(parseDockerBuildCacheBytes(df('0B')), 0);
      });

      test('ignores the percentage suffix', () {
        expect(parseDockerBuildCacheBytes(df('1.2GB (45%)')), 1200000000);
      });

      test('an empty string is unknown', () {
        expect(parseDockerBuildCacheBytes(''), isNull);
      });

      test('garbage JSON is unknown', () {
        expect(parseDockerBuildCacheBytes('{"Type":"Build Cache",'), isNull);
        expect(parseDockerBuildCacheBytes('not json at all'), isNull);
        expect(
          parseDockerBuildCacheBytes('{"Type":"Build Cache","Reclaimable":7}'),
          isNull,
        );
        expect(parseDockerBuildCacheBytes(df('lots')), isNull);
        expect(parseDockerBuildCacheBytes(df('12XB')), isNull);
      });
    });

    test('is listed with the size Docker reports', () async {
      final runner = _RecordingRunner(stdoutFor: {dfCommand: df('2GB')});
      final targets = await cleanerWith(runner)
          .survey(home: home.path, windows: false, macOS: true);
      expect(targets.single.sizeBytes, 2000000000);
      expect(targets.single.paths, isEmpty);
      expect(targets.single.usesCommand, isTrue);
      // measure keeps Docker's number rather than sizing no folders.
      final measured = await cleanerWith(runner).measure(targets);
      expect(measured.single.sizeBytes, 2000000000);
    });

    test('a malformed df line is never offered', () async {
      final runner = _RecordingRunner(
        stdoutFor: {dfCommand: '{"Type":"Build Cache","Reclaimable":'},
      );
      final targets = await cleanerWith(runner)
          .survey(home: home.path, windows: false, macOS: true);
      expect(targets, isEmpty);
      expect(runner.commands, [dfCommand]);
    });

    test('is hidden when Docker answers with nothing readable', () async {
      final targets = await cleanerWith(_RecordingRunner())
          .survey(home: home.path, windows: false, macOS: true);
      expect(targets, isEmpty);
    });

    test('warns, and never cleans, when Docker is not running', () async {
      final runner = _RecordingRunner(failing: {dfCommand});
      final cleaner = cleanerWith(runner);
      final targets = await cleaner.survey(
        home: home.path,
        windows: false,
        macOS: true,
      );
      expect(targets.single.toolNotRunning, isTrue);
      expect(targets.single.sizeBytes, isNull);
      final measured = await cleaner.measure(targets);
      expect(measured.single.toolNotRunning, isTrue);
      final outcomes = await cleaner.clean(
        measured,
        home: home.path,
        windows: false,
      );
      expect(outcomes, isEmpty);
      expect(runner.commands, [dfCommand]);
    });

    test('is hidden when docker is not installed', () async {
      final runner = _RecordingRunner(stdoutFor: {dfCommand: df('2GB')});
      final targets = await cleanerWith(
        runner,
        toolchain: ToolchainProbe(environment: {'PATH': ''}, windows: false),
      ).survey(home: home.path, windows: false, macOS: true);
      expect(targets, isEmpty);
      expect(runner.commands, isEmpty);
    });

    test('cleans with exactly docker builder prune -f', () async {
      final runner = _RecordingRunner(stdoutFor: {dfCommand: df('2GB')});
      final cleaner = cleanerWith(runner);
      final targets = await cleaner.survey(
        home: home.path,
        windows: false,
        macOS: true,
      );
      await cleaner.clean(targets, home: home.path, windows: false);
      expect(
        runner.commands.where(
          (c) => c.executable == 'docker' && c.args.first == 'builder',
        ),
        [
          const CleanCommand('docker', ['builder', 'prune', '-f']),
        ],
      );
    });
  });

  group('registry invariants', () {
    test('Go is cleaned by its own command, never by deletion', () {
      // Go marks everything in the module cache read-only on purpose, so a
      // recursive delete fails partway and leaves it corrupt.
      expect(cacheNamed('Go module cache').command, isNotNull);
    });

    test('every cache has a description explaining the cost', () {
      for (final cache in kGlobalCaches) {
        expect(cache.displayName, isNotEmpty);
        expect(cache.description, isNotEmpty, reason: cache.displayName);
        // A probed cache names its folders at run time instead.
        if (cache.probe == null && cache.sizeProbe == null) {
          expect(cache.relativePaths, isNotEmpty, reason: cache.displayName);
        }
      }
    });

    test('no cache path is absolute or escapes the home directory', () {
      for (final cache in kGlobalCaches) {
        for (final relative in [
          ...cache.relativePaths,
          ...cache.windowsPaths,
        ]) {
          expect(relative, isNot(startsWith('/')), reason: cache.displayName);
          expect(relative, isNot(contains('..')), reason: cache.displayName);
          expect(relative, isNot(contains('*')), reason: cache.displayName);
        }
      }
    });

    test('no cache targets a whole toolchain directory', () {
      // ~/.cargo holds the toolchain itself, ~/.m2 holds settings.xml. Only
      // the cache subdirectories inside them are ever a target.
      const wholeHomes = {
        '.cargo',
        '.m2',
        '.gradle',
        '.npm',
        'go',
        '.pub-cache',
      };
      for (final cache in kGlobalCaches) {
        for (final relative in cache.relativePaths) {
          expect(
            wholeHomes.contains(relative),
            isFalse,
            reason: '${cache.displayName} would delete $relative wholesale',
          );
        }
      }
    });
  });
}

/// Records invocations instead of running anything.
class _RecordingRunner implements ProcessRunner {
  _RecordingRunner({this.stdoutFor = const {}, this.failing = const {}});

  /// Canned output per command; anything else prints nothing.
  final Map<CleanCommand, String> stdoutFor;

  /// Commands that exit non-zero, as `docker` does with its daemon down.
  final Set<CleanCommand> failing;
  final commands = <CleanCommand>[];

  @override
  Future<ProcessOutcome> run(
    CleanCommand command, {
    required String workingDirectory,
    required Duration timeout,
  }) async {
    commands.add(command);
    return ProcessOutcome(
      exitCode: failing.contains(command) ? 1 : 0,
      stdout: stdoutFor[command] ?? '',
      stderr: '',
    );
  }

  @override
  Future<void> killAll() async {}
}
