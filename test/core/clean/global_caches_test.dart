// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kruftle/src/core/clean/global_caches.dart';
import 'package:kruftle/src/core/clean/ollama.dart';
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

  group('Xcode simulator runtimes', () {
    const a = 'F0E756BC-CCA9-4E13-BAE7-7D9FC56549CC';
    const b = '11111111-2222-3333-4444-555555555555';
    const c = '66666666-7777-8888-9999-AAAAAAAAAAAA';
    final now = DateTime.utc(2026, 12, 15);

    String runtime(
      String id,
      String version, {
      String? lastUsedAt,
      bool deletable = true,
      int size = 8067000161,
      String platform = 'com.apple.platform.iphonesimulator',
    }) =>
        '"$id":{"build":"24A434","deletable":$deletable,"identifier":"$id",'
        '"kind":"Patchable Cryptex Disk Image",'
        '${lastUsedAt == null ? '' : '"lastUsedAt":"$lastUsedAt",'}'
        '"platformIdentifier":"$platform",'
        '"runtimeIdentifier":"com.apple.CoreSimulator.SimRuntime.iOS",'
        '"sizeBytes":$size,"state":"Ready","version":"$version"}';

    String list(List<String> entries) => '{${entries.join(',')}}';

    test('offers runtimes unused for 90 days, by lastUsedAt', () {
      final json = list([
        runtime(a, '27.0', lastUsedAt: '2026-11-14T10:27:19Z'),
        runtime(b, '26.0', lastUsedAt: '2026-08-01T00:00:00Z', size: 100),
      ]);
      final chosen = selectUnusedRuntimes(json, now: now);
      expect(chosen.map((r) => r.identifier), [b]);
      expect(chosen.single.sizeBytes, 100);
    });

    test('without lastUsedAt keeps the newest per platform', () {
      final json = list([
        runtime(a, '17.10'),
        runtime(b, '17.9'),
        runtime(c, '10.0', platform: 'com.apple.platform.watchsimulator'),
      ]);
      expect(selectUnusedRuntimes(json, now: now).map((r) => r.identifier), [
        b,
      ]);
    });

    test('never offers a runtime simctl says is not deletable', () {
      final json = list([
        runtime(a, '27.0'),
        runtime(
          b,
          '18.0',
          lastUsedAt: '2025-01-01T00:00:00Z',
          deletable: false,
        ),
      ]);
      expect(selectUnusedRuntimes(json, now: now), isEmpty);
    });

    test('malformed output offers nothing', () {
      expect(selectUnusedRuntimes('not json', now: now), isEmpty);
      expect(selectUnusedRuntimes('{"a":', now: now), isEmpty);
      expect(selectUnusedRuntimes('[]', now: now), isEmpty);
      expect(
        selectUnusedRuntimes(
          list([
            runtime('../../etc', '1.0', lastUsedAt: '2020-01-01T00:00:00Z'),
          ]),
          now: now,
        ),
        isEmpty,
      );
      expect(
        selectUnusedRuntimes(
          '{"x":{"deletable":true,"identifier":"$a","sizeBytes":"big",'
          '"version":"1.0","platformIdentifier":"p"}}',
          now: now,
        ),
        isEmpty,
      );
    });

    test(
      'deletes by identifier and reports only what is really gone',
      () async {
        final before = list([
          runtime(a, '26.0', lastUsedAt: '2020-01-01T00:00:00Z', size: 10),
          runtime(b, '25.0', lastUsedAt: '2020-01-01T00:00:00Z', size: 5),
        ]);
        final runner = _SequenceRunner([
          before,
          '',
          '',
          list([
            runtime(b, '25.0', lastUsedAt: '2020-01-01T00:00:00Z', size: 5),
          ]),
        ]);
        final result = await deleteUnusedSimulatorRuntimes(
          runner,
          const Duration(minutes: 1),
        );
        expect(runner.commands.map((c) => c.args.join(' ')), [
          'simctl runtime list -j',
          'simctl runtime delete $a',
          'simctl runtime delete $b',
          'simctl runtime list -j',
        ]);
        expect(result.succeeded, isFalse);
        expect(result.message, contains('25.0'));
        expect(result.message, isNot(contains('26.0')));
      },
    );

    test('has no folders, so the delete gate never permits a path', () {
      final cache = cacheNamed('Xcode simulator runtimes (unused)');
      expect(cache.relativePaths, isEmpty);
      expect(cache.commandOnly, isTrue);
      expect(cache.macOSOnly, isTrue);
    });
  });

  group('iOS DeviceSupport', () {
    test('reads names with and without a model prefix', () {
      expect(parseDeviceSupportName('17.5 (21F79)'), (
        model: '',
        version: '17.5',
      ));
      expect(parseDeviceSupportName('iPhone15,2 17.5 (21F79)'), (
        model: 'iPhone15,2',
        version: '17.5',
      ));
      expect(parseDeviceSupportName('16.4.1 (20E252) arm64e'), (
        model: '',
        version: '16.4.1',
      ));
      expect(parseDeviceSupportName('.DS_Store'), isNull);
      expect(parseDeviceSupportName('Caches'), isNull);
    });

    String support(String name, {String platform = 'iOS'}) {
      final dir = Directory(
        p.joinAll([
          home.path,
          'Library/Developer/Xcode',
          '$platform DeviceSupport',
          name,
        ]),
      )..createSync(recursive: true);
      File(p.join(dir.path, 'Symbols')).writeAsStringSync('x' * 10);
      return dir.path;
    }

    test('keeps the newest per platform and model, offers the rest', () {
      final old = support('16.4 (20E247)');
      support('17.10 (21X1)');
      final oldModel = support('iPhone15,2 17.4 (21E219)');
      support('iPhone15,2 17.5 (21F79)');
      support('Watch6,1 10.0 (21R355)', platform: 'watchOS');
      final oldWatch = support('Watch6,1 9.0 (20R362)', platform: 'watchOS');

      expect(
        olderDeviceSupportPaths(home.path)..sort(),
        [old, oldModel, oldWatch]..sort(),
      );
    });

    test('never offers or follows a symlink', () {
      support('17.5 (21F79)');
      final outside = Directory(p.join(home.path, 'precious'))..createSync();
      File(p.join(outside.path, 'keep')).writeAsStringSync('keep');
      final link = Link(
        p.joinAll([
          home.path,
          'Library/Developer/Xcode/iOS DeviceSupport',
          '15.0 (19A346)',
        ]),
      )..createSync(outside.path);

      expect(olderDeviceSupportPaths(home.path), isEmpty);
      expect(
        checkGlobalCacheTarget(link.path, home: home.path, windows: false),
        isNotNull,
      );
    });

    test('older folders pass the delete gate; the newest does not', () {
      final old = support('16.4 (20E247)');
      final newest = support('17.5 (21F79)');
      expect(
        checkGlobalCacheTarget(old, home: home.path, windows: false),
        isNull,
      );
      expect(
        checkGlobalCacheTarget(newest, home: home.path, windows: false),
        SafetyViolation.notAllowListed,
      );
    });

    test('a clean removes only the older folders', () async {
      final old = support('16.4 (20E247)');
      final newest = support('17.5 (21F79)');
      final cache = cacheNamed('iOS DeviceSupport (older versions)');
      final cleaner = GlobalCacheCleaner(
        runner: _RecordingRunner(),
        sizer: Sizer(mode: SizeMode.apparent),
        registry: [cache],
      );
      final targets = await cleaner.survey(home: home.path, macOS: true);
      expect(targets.single.paths, [old]);
      final outcomes = await cleaner.clean(
        targets,
        home: home.path,
        windows: false,
      );
      expect(outcomes.single.status, StepStatus.success);
      expect(Directory(old).existsSync(), isFalse);
      expect(Directory(newest).existsSync(), isTrue);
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

  group('Ollama models', () {
    const header =
        'NAME                 ID              SIZE      MODIFIED     \n';
    const llama =
        'llama3.2:3b          a80c4f17acd5    2.0 GB    3 months ago    \n';
    const gemma =
        'gemma4:latest        c6eb396dbd59    9.6 GB    9 months ago    \n';
    const rmLlama = CleanCommand('ollama', ['rm', 'llama3.2:3b']);

    ToolchainProbe withOllama() {
      final bin = Directory(p.join(home.path, 'bin'))..createSync();
      File(p.join(bin.path, 'ollama')).createSync();
      return ToolchainProbe(environment: {'PATH': bin.path}, windows: false);
    }

    GlobalCacheCleaner cleanerWith(
      ProcessRunner runner, {
      ToolchainProbe? toolchain,
    }) => GlobalCacheCleaner(
      runner: runner,
      toolchain: toolchain ?? withOllama(),
      sizer: Sizer(mode: SizeMode.apparent),
      registry: [cacheNamed('Ollama')],
    );

    Future<List<GlobalCacheTarget>> survey(GlobalCacheCleaner cleaner) =>
        cleaner.survey(home: home.path, windows: false, macOS: false);

    group('parser', () {
      test('reads name, id, size and modified', () {
        expect(parseOllamaList('$header$llama'), [
          (
            name: 'llama3.2:3b',
            id: 'a80c4f17acd5',
            sizeBytes: 2000000000,
            modified: '3 months ago',
          ),
        ]);
      });

      test('reads B, KB, MB, GB and TB as decimal units', () {
        int size(String text) =>
            parseOllamaList('m:1  a80c4f17acd5  $text  2 days ago')
                .single
                .sizeBytes;
        expect(size('512 B'), 512);
        expect(size('20.5 KB'), 20500);
        expect(size('274 MB'), 274000000);
        expect(size('4.7 GB'), 4700000000);
        expect(size('1.2 TB'), 1200000000000);
      });

      test('ignores the header, blank lines and Windows line ends', () {
        expect(parseOllamaList(header), isEmpty);
        expect(parseOllamaList(''), isEmpty);
        expect(
          parseOllamaList('$header\n$llama\n  \n'.replaceAll('\n', '\r\n')),
          hasLength(1),
        );
      });

      test('drops malformed rows', () {
        for (final row in [
          'llama3.2:3b',
          'llama3.2:3b  a80c4f17acd5',
          'llama3.2:3b  not-an-id  2.0 GB  now',
          'llama3.2:3b  a80c4f17acd5  lots  now',
          'llama3.2:3b  a80c4f17acd5  2.0 XB  now',
          'cloud:120b   a80c4f17acd5  -       now',
        ]) {
          expect(parseOllamaList(row), isEmpty, reason: row);
        }
      });

      test('drops unsafe names', () {
        for (final name in [
          '-f',
          '--all',
          'two words',
          '../blobs',
          'a/b',
          r'a\b',
          'a;b',
          'a|b',
          'a&b',
          r'a$b',
          'a`b',
          'a*',
          '%PATH%',
          'a"b',
        ]) {
          expect(isSafeOllamaName(name), isFalse, reason: name);
          expect(
            parseOllamaList('$name  a80c4f17acd5  2.0 GB  now'),
            isEmpty,
            reason: name,
          );
        }
      });
    });

    test('the models folder follows OLLAMA_MODELS, else the home folder', () {
      expect(
        ollamaModelsPath('/home/dev', environment: {'OLLAMA_MODELS': '/big'}),
        '/big',
      );
      expect(
        ollamaModelsPath('/home/dev', environment: {}),
        p.join('/home/dev', '.ollama', 'models'),
      );
    });

    test('each model is a target of its own', () async {
      final runner = _RecordingRunner(
        stdoutFor: {kListOllamaModels: '$header$llama$gemma'},
      );
      final cleaner = cleanerWith(runner);
      final targets = await cleaner.measure(await survey(cleaner));
      expect(targets.map((t) => t.model), ['llama3.2:3b', 'gemma4:latest']);
      expect(targets.map((t) => t.sizeBytes), [2000000000, 9600000000]);
      expect(targets.map((t) => t.key).toSet(), hasLength(2));
      expect(targets.every((t) => t.paths.isEmpty), isTrue);
    });

    test('warns, and never cleans, when Ollama is not running', () async {
      final runner = _RecordingRunner(failing: {kListOllamaModels});
      final cleaner = cleanerWith(runner);
      final targets = await survey(cleaner);
      expect(targets.single.toolNotRunning, isTrue);
      expect(targets.single.model, isNull);
      expect(await cleaner.clean(targets, home: home.path), isEmpty);
      expect(runner.commands, [kListOllamaModels]);
    });

    test('running with no models offers nothing', () async {
      final runner = _RecordingRunner(stdoutFor: {kListOllamaModels: header});
      expect(await survey(cleanerWith(runner)), isEmpty);
    });

    test('is hidden, and never asked, when ollama is not installed', () async {
      final runner = _RecordingRunner();
      final targets = await survey(
        cleanerWith(
          runner,
          toolchain: ToolchainProbe(environment: {'PATH': ''}, windows: false),
        ),
      );
      expect(targets, isEmpty);
      expect(runner.commands, isEmpty);
    });

    test('removes only the chosen model, then lists again', () async {
      final runner = _SequenceRunner([
        '$header$llama$gemma',
        '',
        '$header$gemma',
      ]);
      final cleaner = cleanerWith(runner);
      final targets = await survey(cleaner);
      final outcomes = await cleaner.clean([targets.first], home: home.path);
      expect(runner.commands, [kListOllamaModels, rmLlama, kListOllamaModels]);
      expect(outcomes.single.status, StepStatus.success);
      expect(outcomes.single.model, 'llama3.2:3b');
    });

    test('reports a model that is still there, with the error', () async {
      final runner = _RecordingRunner(
        stdoutFor: {kListOllamaModels: '$header$llama'},
        failing: {rmLlama},
        stderr: 'permission denied',
      );
      final cleaner = cleanerWith(runner);
      final outcome = (await cleaner.clean(
        await survey(cleaner),
        home: home.path,
      )).single;
      expect(outcome.status, StepStatus.failed);
      expect(outcome.bytesFreed, 0);
      expect(outcome.message, contains('Still installed: llama3.2:3b'));
      expect(outcome.message, contains('permission denied'));
    });

    test('claims nothing when the models cannot be listed again', () async {
      final result = await removeOllamaModel(
        _RecordingRunner(failing: {kListOllamaModels}),
        'llama3.2:3b',
        const Duration(seconds: 1),
      );
      expect(result.succeeded, isFalse);
      expect(result.message, contains('Could not confirm'));
    });

    test('an unsafe name never reaches the command line', () async {
      final runner = _RecordingRunner();
      final result = await removeOllamaModel(
        runner,
        '--all',
        const Duration(seconds: 1),
      );
      expect(result.succeeded, isFalse);
      expect(runner.commands, isEmpty);
    });

    test('the delete gate never permits anything under .ollama', () {
      for (final relative in [
        '.ollama',
        '.ollama/models',
        '.ollama/models/blobs',
        '.ollama/models/manifests',
      ]) {
        final dir = Directory(p.joinAll([home.path, ...relative.split('/')]))
          ..createSync(recursive: true);
        for (final windows in [true, false]) {
          expect(
            checkGlobalCacheTarget(dir.path, home: home.path, windows: windows),
            SafetyViolation.notAllowListed,
            reason: relative,
          );
        }
      }
      expect(cacheNamed('Ollama').commandOnly, isTrue);
      expect(cacheNamed('Ollama').resolve(home: home.path), isEmpty);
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
        if (cache.probe == null &&
            cache.sizeProbe == null &&
            cache.lister == null &&
            !cache.perModel) {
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
  _RecordingRunner({
    this.stdoutFor = const {},
    this.failing = const {},
    this.stderr = '',
  });

  /// Canned output per command; anything else prints nothing.
  final Map<CleanCommand, String> stdoutFor;

  /// Commands that exit non-zero, as `docker` does with its daemon down.
  final Set<CleanCommand> failing;

  /// What the [failing] commands print to stderr.
  final String stderr;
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
      stderr: failing.contains(command) ? stderr : '',
    );
  }

  @override
  Future<void> killAll() async {}
}

/// Answers each command with the next canned stdout, in order.
class _SequenceRunner implements ProcessRunner {
  _SequenceRunner(this.outputs);

  final List<String> outputs;
  final commands = <CleanCommand>[];

  @override
  Future<ProcessOutcome> run(
    CleanCommand command, {
    required String workingDirectory,
    required Duration timeout,
  }) async {
    final out = outputs[commands.length];
    commands.add(command);
    return ProcessOutcome(exitCode: 0, stdout: out, stderr: '');
  }

  @override
  Future<void> killAll() async {}
}
