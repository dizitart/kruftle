// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/clean.dart';
import '../models/stack.dart';
import '../scan/sizer.dart';
import '../scan/toolchain.dart';
import 'process_runner.dart';
import 'safety.dart';

/// A cache that lives in the user's home directory rather than in any one
/// project, shared by every project that uses that toolchain.
///
/// These are kept separate from the project scan on purpose. They are not
/// inside the folder the user chose, they are shared state, and emptying one
/// costs a re-download for *every* project on the machine — so they get their
/// own screen and their own confirmation rather than riding along with a
/// per-project cleanup.
class GlobalCache {
  const GlobalCache({
    required this.id,
    required this.displayName,
    required this.description,
    required this.relativePaths,
    this.command,
    this.tool,
    this.windowsPaths = const [],
    this.macOSOnly = false,
    this.probe,
    this.sizeProbe,
  });

  final StackId id;
  final String displayName;

  /// What the user gives up by emptying it.
  final String description;

  /// Paths relative to the home directory, POSIX platforms.
  ///
  /// Always written with forward slashes, on every platform, and split into
  /// segments when joined. A literal `AppData\Local\npm-cache` survives
  /// `p.join` on Windows but becomes one nonsense segment anywhere else, which
  /// makes the Windows behaviour impossible to test off Windows.
  final List<String> relativePaths;

  /// Where the same cache lives on Windows, when it differs.
  final List<String> windowsPaths;

  /// The official way to empty it, where the toolchain offers one.
  final CleanCommand? command;

  final String? tool;

  /// Offered on macOS only.
  final bool macOSOnly;

  /// Asks the toolchain which folders this cache covers right now, for a cache
  /// whose folders can't be named ahead of time.
  ///
  /// A probed cache is cleaned by its [command] and nothing else. It has no
  /// [relativePaths], so [checkGlobalCacheTarget] never permits a delete of
  /// any folder the probe returned: those paths exist only to be sized.
  final CacheProbe? probe;

  /// Asks the toolchain how many bytes this cache holds, for a cache with no
  /// folders Kruftle may look at (Docker's lives inside its VM). When the
  /// size can't be known the cache is not offered; when the tool is installed
  /// but not running it is shown with a warning instead (see
  /// [GlobalCacheTarget.toolNotRunning]).
  ///
  /// Like [probe], a size-probed cache is cleaned by its [command] only.
  final CacheSizeProbe? sizeProbe;

  /// Whether this cache may only ever be emptied by its own command.
  bool get commandOnly => probe != null || sizeProbe != null;

  /// Absolute paths that exist on this machine.
  List<String> resolve({String? home, bool? windows}) {
    final isWindows = windows ?? Platform.isWindows;
    final base =
        home ??
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'];
    if (base == null) return const [];

    final candidates = isWindows && windowsPaths.isNotEmpty
        ? windowsPaths
        : relativePaths;

    return [
      for (final relative in candidates)
        if (Directory(p.joinAll([base, ...relative.split('/')])).existsSync())
          p.joinAll([base, ...relative.split('/')]),
    ];
  }
}

/// Finds the folders a probed [GlobalCache] covers. Returns absolute paths
/// that exist; an empty list means there is nothing to offer.
typedef CacheProbe = Future<List<String>> Function(
  ProcessRunner runner,
  String home,
);

/// Measures a [GlobalCache] that has no folders of its own. `bytes` is null
/// when the tool can't answer; `notRunning` says the tool itself failed (for
/// Docker: the daemon is down) rather than its answer being unreadable.
typedef CacheSizeProbe = Future<({int? bytes, bool notRunning})> Function(
  ProcessRunner runner,
);

/// Every global cache Kruftle knows how to empty.
///
/// Same extension model as the stack registry: one entry, no subclass.
const List<GlobalCache> kGlobalCaches = [
  GlobalCache(
    id: StackId.gradle,
    displayName: 'Gradle',
    description:
        'Downloaded dependencies, wrapper distributions and build '
        'caches shared by every Gradle project.',
    relativePaths: ['.gradle/caches', '.gradle/wrapper'],
    tool: 'gradle',
  ),
  GlobalCache(
    id: StackId.rust,
    displayName: 'Cargo registry',
    description:
        'Crate sources and downloads. Re-fetched on the next build '
        'that needs them.',
    relativePaths: ['.cargo/registry', '.cargo/git'],
    tool: 'cargo',
  ),
  GlobalCache(
    id: StackId.maven,
    displayName: 'Maven repository',
    description:
        'The local ~/.m2 repository. Emptying it means re-resolving '
        'every dependency of every Maven project.',
    relativePaths: ['.m2/repository'],
    tool: 'mvn',
  ),
  GlobalCache(
    id: StackId.dart,
    displayName: 'Pub cache',
    description: 'Downloaded Dart and Flutter packages.',
    relativePaths: ['.pub-cache/hosted', '.pub-cache/git'],
    windowsPaths: ['AppData/Local/Pub/Cache/hosted'],
    tool: 'dart',
  ),
  GlobalCache(
    id: StackId.node,
    displayName: 'npm cache',
    description: 'The npm content-addressable download cache.',
    relativePaths: ['.npm/_cacache'],
    windowsPaths: ['AppData/Local/npm-cache'],
    command: CleanCommand('npm', ['cache', 'clean', '--force']),
    tool: 'npm',
  ),
  GlobalCache(
    id: StackId.go,
    displayName: 'Go module cache',
    description:
        'Downloaded modules and the build cache. Go has its own '
        'command for this, which handles the read-only files correctly.',
    relativePaths: ['go/pkg/mod', '.cache/go-build'],
    windowsPaths: ['go/pkg/mod'],
    // Deleting Go's module cache by hand fails: it marks everything
    // read-only on purpose. `go clean` is the only thing that gets it right.
    command: CleanCommand('go', ['clean', '-modcache', '-cache']),
    tool: 'go',
  ),
  GlobalCache(
    id: StackId.xcode,
    displayName: 'Xcode DerivedData',
    description:
        'Xcode build products and indexes. Regenerated on the next '
        'build, at the cost of a slow first one.',
    relativePaths: ['Library/Developer/Xcode/DerivedData'],
  ),
  GlobalCache(
    id: StackId.xcode,
    displayName: 'Xcode simulators (unavailable)',
    description:
        'Simulators for iOS versions no longer installed in Xcode. '
        "They can't be booted any more. Deleted with Apple's own "
        'simctl command.',
    // No relativePaths on purpose: the Devices folder also holds simulators
    // that still work. The probe names just the dead ones, for sizing only.
    relativePaths: [],
    command: CleanCommand('xcrun', ['simctl', 'delete', 'unavailable']),
    tool: 'xcrun',
    macOSOnly: true,
    probe: unavailableSimulatorPaths,
  ),
  GlobalCache(
    id: StackId.docker,
    displayName: 'Docker build cache',
    description:
        "Docker's build cache. Rebuilt on the next build, which will be "
        "slower. Deleted with Docker's own prune command. Images, "
        'containers and volumes are left alone.',
    // No relativePaths on purpose: the cache lives inside Docker's VM disk
    // (Docker.raw on macOS), which must never be touched. Sized by asking
    // Docker, emptied by Docker.
    relativePaths: [],
    command: CleanCommand('docker', ['builder', 'prune', '-f']),
    tool: 'docker',
    sizeProbe: dockerBuildCacheBytes,
  ),
];

/// The reclaimable bytes of the 'Build Cache' row in the output of
/// `docker system df --format '{{json .}}'` (one JSON object per line).
///
/// Returns null when there is no such row or it can't be read, so a strange
/// line can never turn into an offer to clean.
int? parseDockerBuildCacheBytes(String output) {
  for (final line in const LineSplitter().convert(output)) {
    final Object? row;
    try {
      row = jsonDecode(line.trim());
    } on FormatException {
      continue;
    }
    if (row is! Map || row['Type'] != 'Build Cache') continue;
    final reclaimable = row['Reclaimable'];
    return reclaimable is String ? parseDockerSize(reclaimable) : null;
  }
  return null;
}

/// Bytes in a Docker size such as '12.3GB', '512MB', '0B' or '1.2GB (45%)'.
/// Docker prints decimal units. Returns null for anything else.
int? parseDockerSize(String text) {
  final match = RegExp(
    r'^\s*(\d+(?:\.\d+)?)\s*([kKMGTP]?B)\s*(?:\(\d+(?:\.\d+)?%\))?\s*$',
  ).firstMatch(text);
  if (match == null) return null;
  const units = {
    'B': 1,
    'kB': 1000,
    'KB': 1000,
    'MB': 1000 * 1000,
    'GB': 1000 * 1000 * 1000,
    'TB': 1000 * 1000 * 1000 * 1000,
    'PB': 1000 * 1000 * 1000 * 1000 * 1000,
  };
  final unit = units[match.group(2)];
  if (unit == null) return null;
  return (double.parse(match.group(1)!) * unit).round();
}

/// The size of Docker's build cache, as Docker itself reports it. `bytes` is
/// null when Docker isn't running or its answer can't be read.
Future<({int? bytes, bool notRunning})> dockerBuildCacheBytes(
  ProcessRunner runner,
) async {
  final result = await runner.run(
    const CleanCommand('docker', ['system', 'df', '--format', '{{json .}}']),
    workingDirectory: Directory.systemTemp.path,
    timeout: const Duration(seconds: 30),
  );
  if (!result.succeeded) return (bytes: null, notRunning: true);
  return (bytes: parseDockerBuildCacheBytes(result.stdout), notRunning: false);
}

/// Where CoreSimulator keeps one folder per simulator, named by its UDID.
const String kSimulatorDevicesPath = 'Library/Developer/CoreSimulator/Devices';

/// The simulator UDIDs in the output of
/// `xcrun simctl list devices unavailable -j`.
///
/// Anything that is not a well-formed UDID is dropped, so a strange line in
/// the output can never become a path outside the Devices folder.
List<String> parseUnavailableSimulatorUdids(String json) {
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return const [];
  }
  if (decoded is! Map || decoded['devices'] is! Map) return const [];

  final udid = RegExp(r'^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$');
  return [
    for (final devices in (decoded['devices'] as Map).values)
      if (devices is List)
        for (final device in devices)
          if (device is Map &&
              device['isAvailable'] != true &&
              device['udid'] is String &&
              udid.hasMatch(device['udid'] as String))
            device['udid'] as String,
  ];
}

/// The folders of the simulators `simctl` itself calls unavailable, so the
/// size shown is what `simctl delete unavailable` will actually free.
Future<List<String>> unavailableSimulatorPaths(
  ProcessRunner runner,
  String home,
) async {
  final result = await runner.run(
    const CleanCommand('xcrun', [
      'simctl',
      'list',
      'devices',
      'unavailable',
      '-j',
    ]),
    workingDirectory: Directory.systemTemp.path,
    timeout: const Duration(seconds: 30),
  );
  if (!result.succeeded) return const [];

  final devices = p.joinAll([home, ...kSimulatorDevicesPath.split('/')]);
  return [
    for (final udid in parseUnavailableSimulatorUdids(result.stdout))
      if (Directory(p.join(devices, udid)).existsSync() &&
          !Link(p.join(devices, udid)).existsSync())
        p.join(devices, udid),
  ];
}

/// One global cache as it exists on this machine right now.
class GlobalCacheTarget {
  const GlobalCacheTarget({
    required this.cache,
    required this.paths,
    required this.toolAvailable,
    this.sizeBytes,
    this.toolNotRunning = false,
  });

  final GlobalCache cache;

  /// Absolute paths that exist. Never empty — a cache with nothing on disk is
  /// not offered at all — except for a size-probed cache, which has none.
  final List<String> paths;

  /// Whether the official command can be run. Where a cache has a command,
  /// this decides whether it is used instead of deletion.
  final bool toolAvailable;

  final int? sizeBytes;

  /// The tool is installed but not running (Docker's daemon is down), so the
  /// cache can be neither measured nor emptied. Shown as a warning only;
  /// [clean] skips it.
  final bool toolNotRunning;

  bool get usesCommand => cache.command != null && toolAvailable;

  GlobalCacheTarget withSize(int bytes) => GlobalCacheTarget(
    cache: cache,
    paths: paths,
    toolAvailable: toolAvailable,
    sizeBytes: bytes,
    toolNotRunning: toolNotRunning,
  );
}

class GlobalCacheOutcome {
  const GlobalCacheOutcome({
    required this.cache,
    required this.status,
    required this.bytesFreed,
    this.message,
  });

  final GlobalCache cache;
  final StepStatus status;
  final int bytesFreed;
  final String? message;
}

/// The only paths Kruftle will ever remove from the home directory.
///
/// The project safety rails deliberately refuse anything under `$HOME`, which
/// is correct for a per-project scan and useless here. This is the narrow,
/// separate gate for the global caches: a target must be a path the registry
/// itself produced, must genuinely sit inside the home directory, and must not
/// be the home directory or a link.
SafetyViolation? checkGlobalCacheTarget(
  String target, {
  String? home,
  bool? windows,
  List<GlobalCache> registry = kGlobalCaches,
  bool Function(String)? isLink,
  bool Function(String)? directoryExists,
}) {
  final isWindows = windows ?? Platform.isWindows;
  final base =
      home ??
      Platform.environment['HOME'] ??
      Platform.environment['USERPROFILE'];
  if (base == null) return SafetyViolation.outsideRoot;

  final permitted = {
    for (final cache in registry)
      for (final path in cache.resolve(home: base, windows: isWindows))
        p.canonicalize(path),
  };
  if (!permitted.contains(p.canonicalize(target))) {
    return SafetyViolation.notAllowListed;
  }

  final link = isLink ?? (String q) => Link(q).existsSync();
  if (link(target)) return SafetyViolation.symlink;

  final exists = directoryExists ?? (String q) => Directory(q).existsSync();
  if (!exists(target)) return SafetyViolation.notADirectory;

  if (p.canonicalize(target) == p.canonicalize(base)) {
    return SafetyViolation.forbiddenRoot;
  }
  if (!p.isWithin(p.canonicalize(base), p.canonicalize(target))) {
    return SafetyViolation.outsideRoot;
  }

  return null;
}

/// Surveys and empties the global caches.
class GlobalCacheCleaner {
  GlobalCacheCleaner({
    ProcessRunner? runner,
    Sizer? sizer,
    ToolchainProbe? toolchain,
    this.registry = kGlobalCaches,
    this.stepTimeout = const Duration(minutes: 10),
  }) : _runner = runner ?? SystemProcessRunner(),
       _sizer = sizer ?? Sizer(),
       _toolchain = toolchain ?? ToolchainProbe.shared;

  final ProcessRunner _runner;
  final Sizer _sizer;
  final ToolchainProbe _toolchain;
  final List<GlobalCache> registry;
  final Duration stepTimeout;

  /// Which caches exist here, and whether their tool is installed. Sizes are
  /// measured separately, because they are slow.
  Future<List<GlobalCacheTarget>> survey({
    String? home,
    bool? windows,
    bool? macOS,
  }) async {
    final isMacOS = macOS ?? Platform.isMacOS;
    final base =
        home ??
        Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'];

    final targets = <GlobalCacheTarget>[];
    for (final cache in registry) {
      if (cache.macOSOnly && !isMacOS) continue;

      final toolAvailable =
          cache.tool == null ||
          await _toolchain.status(cache.tool) == ToolStatus.available;

      if (cache.sizeProbe != null) {
        // No folders to show: the size comes from the tool, and without the
        // tool there is nothing to offer. Installed but not running is worth
        // a warning, so the user knows why the cache can't be emptied.
        if (!toolAvailable) continue;
        final (:bytes, :notRunning) = await cache.sizeProbe!(_runner);
        if (notRunning) {
          targets.add(
            GlobalCacheTarget(
              cache: cache,
              paths: const [],
              toolAvailable: toolAvailable,
              toolNotRunning: true,
            ),
          );
          continue;
        }
        if (bytes == null || bytes <= 0) continue;
        targets.add(
          GlobalCacheTarget(
            cache: cache,
            paths: const [],
            toolAvailable: toolAvailable,
            sizeBytes: bytes,
          ),
        );
        continue;
      }

      final List<String> paths;
      if (cache.probe != null) {
        // Without its tool a probed cache can neither be found nor cleaned.
        if (!toolAvailable || base == null) continue;
        paths = await cache.probe!(_runner, base);
      } else {
        paths = cache.resolve(home: home, windows: windows);
      }
      if (paths.isEmpty) continue;

      targets.add(
        GlobalCacheTarget(
          cache: cache,
          paths: paths,
          toolAvailable: toolAvailable,
        ),
      );
    }
    return targets;
  }

  Future<List<GlobalCacheTarget>> measure(
    List<GlobalCacheTarget> targets, {
    void Function(GlobalCacheTarget)? onMeasured,
  }) async {
    final sizes = await _sizer.measureAll([
      for (final target in targets) ...target.paths,
    ]);

    return [
      for (final target in targets)
        if (target.cache.sizeProbe != null)
          target
        else
          target.withSize(
            target.paths.fold(0, (sum, path) => sum + (sizes[path] ?? 0)),
          ),
    ];
  }

  /// Empties [targets], preferring each toolchain's own command.
  Future<List<GlobalCacheOutcome>> clean(
    List<GlobalCacheTarget> targets, {
    String? home,
    bool? windows,
  }) async {
    final outcomes = <GlobalCacheOutcome>[];

    for (final target in targets) {
      if (target.toolNotRunning) continue;
      final sizeProbe = target.cache.sizeProbe;
      final before = await _sizer.measureAll(target.paths);
      final beforeBytes = sizeProbe != null
          ? ((await sizeProbe(_runner)).bytes ?? target.sizeBytes ?? 0)
          : before.values.fold(0, (a, b) => a + b);

      if (target.usesCommand) {
        final result = await _runner.run(
          target.cache.command!,
          // Run somewhere harmless: these commands act on the user's home
          // configuration, not on whatever directory we happen to be in.
          workingDirectory: Directory.systemTemp.path,
          timeout: stepTimeout,
        );
        final after = sizeProbe != null
            ? {'': (await sizeProbe(_runner)).bytes ?? beforeBytes}
            : await _sizer.measureAll(target.paths);
        outcomes.add(
          GlobalCacheOutcome(
            cache: target.cache,
            status: result.timedOut
                ? StepStatus.timedOut
                : result.succeeded
                ? StepStatus.success
                : StepStatus.failed,
            bytesFreed: _freed(beforeBytes, after),
            message: result.succeeded ? null : result.stderr.trim(),
          ),
        );
        continue;
      }

      // A command-only cache whose tool has gone missing is refused, never
      // deleted by hand. The allow-list below would refuse it too; this says
      // so plainly instead of relying on that.
      if (target.cache.commandOnly) {
        outcomes.add(
          GlobalCacheOutcome(
            cache: target.cache,
            status: StepStatus.refused,
            bytesFreed: 0,
            message: '${target.cache.tool} is not available.',
          ),
        );
        continue;
      }

      SafetyViolation? refusal;
      for (final path in target.paths) {
        final violation = checkGlobalCacheTarget(
          path,
          home: home,
          windows: windows,
          registry: registry,
        );
        if (violation != null) {
          refusal = violation;
          continue;
        }
        try {
          await Directory(path).delete(recursive: true);
        } on FileSystemException catch (e) {
          refusal = null;
          outcomes.add(
            GlobalCacheOutcome(
              cache: target.cache,
              status: StepStatus.failed,
              bytesFreed: 0,
              message: e.message,
            ),
          );
          break;
        }
      }

      if (outcomes.isNotEmpty && outcomes.last.cache == target.cache) continue;

      final after = await _sizer.measureAll(target.paths);
      outcomes.add(
        GlobalCacheOutcome(
          cache: target.cache,
          status: refusal != null ? StepStatus.refused : StepStatus.success,
          bytesFreed: _freed(beforeBytes, after),
          message: refusal?.message,
        ),
      );
    }

    return outcomes;
  }

  int _freed(int before, Map<String, int> after) {
    final remaining = after.values.fold(0, (a, b) => a + b);
    final freed = before - remaining;
    return freed < 0 ? 0 : freed;
  }
}
