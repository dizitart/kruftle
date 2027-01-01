// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kruftle/src/core/models/stack.dart';
import 'package:kruftle/src/core/registry/stack_registry.dart';
import 'package:path/path.dart' as p;

DirListing listing({
  Set<String> files = const {},
  Set<String> dirs = const {},
  String path = '',
}) => DirListing(path: path, files: files, directories: dirs);

/// A real directory, for the resolvers that have to read a file's contents.
DirListing onDisk(Map<String, String> contents) {
  final dir = Directory.systemTemp.createTempSync('kruftle_listing');
  addTearDown(() => dir.deleteSync(recursive: true));
  for (final entry in contents.entries) {
    File(p.join(dir.path, entry.key)).writeAsStringSync(entry.value);
  }
  return listing(path: dir.path, files: contents.keys.toSet());
}

void main() {
  const registry = StackRegistry();

  group('detection', () {
    /// Each case: a directory's contents, and the stacks that must be found.
    /// Table-driven so adding a language means adding a row, not a test.
    const cases = <(String, Set<String>, Set<String>, Set<StackId>)>[
      ('rust crate', {'Cargo.toml'}, {'src'}, {StackId.rust}),
      ('go module', {'go.mod'}, {}, {StackId.go}),
      ('zig project', {'build.zig'}, {}, {StackId.zig}),
      ('maven project', {'pom.xml'}, {}, {StackId.maven}),
      ('gradle kotlin dsl', {'build.gradle.kts'}, {}, {StackId.gradle}),
      ('node package', {'package.json'}, {}, {StackId.node}),
      ('python poetry', {'pyproject.toml'}, {}, {StackId.python}),
      ('ruby gem', {'Gemfile'}, {}, {StackId.ruby}),
      ('elixir mix', {'mix.exs'}, {}, {StackId.elixir}),
      ('cmake project', {'CMakeLists.txt'}, {}, {StackId.cmake}),
      ('makefile only', {'Makefile'}, {}, {StackId.make}),
      ('dotnet csproj', {'App.csproj'}, {}, {StackId.dotnet}),
      ('swift package', {'Package.swift'}, {}, {StackId.swift}),
      ('plain dart package', {'pubspec.yaml'}, {'lib'}, {StackId.dart}),
      (
        'flutter app',
        {'pubspec.yaml'},
        {'lib', 'macos', 'windows'},
        {StackId.flutter},
      ),

      // Tier 2.
      ('bazel workspace', {'MODULE.bazel'}, {}, {StackId.bazel}),
      ('meson project', {'meson.build'}, {}, {StackId.meson}),
      ('ninja build', {'build.ninja'}, {}, {StackId.ninja}),
      ('autotools project', {'configure.ac'}, {}, {StackId.autotools}),
      ('conan recipe', {'conanfile.txt'}, {}, {StackId.conan}),
      ('vcpkg manifest', {'vcpkg.json'}, {}, {StackId.vcpkg}),
      ('platformio project', {'platformio.ini'}, {}, {StackId.platformio}),
      ('haskell stack', {'stack.yaml'}, {}, {StackId.haskell}),
      ('cabal package', {'acme.cabal'}, {}, {StackId.cabal}),
      ('scala sbt', {'build.sbt'}, {}, {StackId.sbt}),
      ('leiningen', {'project.clj'}, {}, {StackId.clojure}),
      ('tools.deps', {'deps.edn'}, {}, {StackId.clojure}),
      ('erlang rebar', {'rebar.config'}, {}, {StackId.erlang}),
      ('ocaml dune', {'dune-project'}, {}, {StackId.ocaml}),
      ('gleam project', {'gleam.toml'}, {}, {StackId.gleam}),
      ('nim package', {'acme.nimble'}, {}, {StackId.nim}),
      ('crystal shard', {'shard.yml'}, {}, {StackId.crystal}),
      ('d dub package', {'dub.json'}, {}, {StackId.dlang}),
      ('fortran fpm', {'fpm.toml'}, {}, {StackId.fortran}),
      ('ada alire', {'alire.toml'}, {}, {StackId.ada}),
      ('deno project', {'deno.json'}, {}, {StackId.deno}),
      ('php composer', {'composer.json'}, {}, {StackId.composer}),
      ('terraform module', {'main.tf'}, {}, {StackId.terraform}),
      ('unity project', {}, {'ProjectSettings', 'Assets'}, {StackId.unity}),
      ('godot project', {'project.godot'}, {}, {StackId.godot}),
      ('julia package', {'Project.toml', 'Manifest.toml'}, {}, {StackId.julia}),
      ('r package', {'DESCRIPTION', 'NAMESPACE'}, {}, {StackId.rlang}),
      ('perl distribution', {'Makefile.PL'}, {}, {StackId.perl}),
      ('elm application', {'elm.json'}, {}, {StackId.elm}),
      ('turborepo config', {'turbo.json'}, {}, {StackId.monorepoCache}),
      ('nx config', {'nx.json'}, {}, {StackId.monorepoCache}),
      ('cocoapods project', {'Podfile'}, {}, {StackId.cocoapods}),
      ('unreal project', {'Shooter.uproject'}, {}, {StackId.unreal}),
      ('purescript spago', {'spago.yaml'}, {}, {StackId.purescript}),
      ('purescript legacy spago', {'spago.dhall'}, {}, {StackId.purescript}),
      ('latexmk project', {'thesis.tex', 'latexmkrc'}, {}, {StackId.latex}),
      ('latexmk dotfile', {'paper.tex', '.latexmkrc'}, {}, {StackId.latex}),
      ('jupyter notebooks', {'analysis.ipynb'}, {}, {StackId.jupyter}),
      ('foundry project', {'foundry.toml'}, {}, {StackId.foundry}),
      ('aws cdk app', {'cdk.json'}, {}, {StackId.cdk}),
      ('pixi workspace', {'pixi.toml'}, {}, {StackId.pixi}),
    ];

    for (final (name, files, dirs, expected) in cases) {
      test('detects $name', () {
        final found = registry
            .detect(listing(files: files, dirs: dirs))
            .map((s) => s.id)
            .toSet();
        expect(found, expected);
      });
    }

    test('xcode project detected from the .xcodeproj bundle directory', () {
      final found = registry
          .detect(listing(dirs: {'Runner.xcodeproj'}))
          .map((s) => s.id);
      expect(found, contains(StackId.xcode));
    });

    test('a cabal-only project is not also claimed by Stack', () {
      final ids = registry
          .detect(listing(files: {'acme.cabal'}))
          .map((s) => s.id)
          .toSet();
      expect(ids, contains(StackId.cabal));
      expect(ids, isNot(contains(StackId.haskell)));
    });

    test('a Node project with turbo.json is claimed by both node and '
        'the monorepo cache stack', () {
      // Unlike cabal/haskell above, this overlap is intentional: Turborepo
      // is layered on top of an ordinary Node project, and the cleaner runs
      // every matching stack's command, so both are supposed to fire.
      final ids = registry
          .detect(listing(files: {'package.json', 'turbo.json'}))
          .map((s) => s.id)
          .toSet();
      expect(ids, containsAll([StackId.node, StackId.monorepoCache]));
    });

    test('an iOS folder with a Podfile is claimed by both Xcode and '
        'CocoaPods', () {
      // What `pod install` leaves behind, as in a Flutter app's `ios/`.
      final ios = listing(
        files: {'Podfile', 'Podfile.lock'},
        dirs: {'Pods', 'Runner.xcodeproj', 'Runner.xcworkspace'},
      );
      final ids = registry.detect(ios).map((s) => s.id).toSet();
      expect(ids, containsAll([StackId.xcode, StackId.cocoapods]));
      expect(registry.byId(StackId.cocoapods)!.commandFor(ios), isNull);
    });

    test('turbo.json wins over nx.json when a repo somehow has both', () {
      final cmd = registry
          .byId(StackId.monorepoCache)!
          .commandFor(listing(files: {'turbo.json', 'nx.json'}));
      expect(cmd, const CleanCommand('npx', ['turbo', 'daemon', 'clean']));
    });

    test('stacks sharing a directory never list the same artifact twice', () {
      // Each stack's artifacts are measured and planned on their own, so a
      // path two matching stacks both list is counted twice in the estimate
      // and deleted twice in the run.
      final relatives = [
        for (final stack in registry.detect(
          listing(files: {'package.json', 'turbo.json', 'nx.json'}),
        ))
          for (final artifact in stack.artifacts) artifact.relative,
      ];
      expect(relatives.toSet().length, relatives.length);
    });

    test('Assets alone does not make a directory a Unity project', () {
      // "Assets" is one of the most common folder names there is. Claiming a
      // directory on it alone would offer to delete a web project's images.
      final ids = registry
          .detect(listing(dirs: {'Assets'}))
          .map((s) => s.id)
          .toSet();
      expect(ids, isNot(contains(StackId.unity)));
    });

    test('a bare .tex file is not assumed to be a latexmk project', () {
      final ids = registry
          .detect(listing(files: {'notes.tex'}))
          .map((s) => s.id)
          .toSet();
      expect(ids, isNot(contains(StackId.latex)));
    });

    test('experiment results are never on the jupyter allow-list', () {
      // mlruns/, wandb/, lightning_logs/ and Hydra outputs/ hold run results
      // that no rebuild can bring back.
      final relatives = registry
          .byId(StackId.jupyter)!
          .artifacts
          .map((a) => a.relative);
      expect(relatives, ['.ipynb_checkpoints']);
    });

    test('out/ and cache/ alone do not make a Foundry project', () {
      expect(registry.detect(listing(dirs: {'out', 'cache'})), isEmpty);
    });

    test('Foundry is cleaned with forge clean, and broadcast/ is kept', () {
      final foundry = registry.byId(StackId.foundry)!;
      expect(foundry.cleanCommand, const CleanCommand('forge', ['clean']));
      expect(foundry.artifacts.map((a) => a.relative), ['out', 'cache']);
    });

    test('a CDK app with a package.json is both CDK and Node', () {
      final app = listing(files: {'cdk.json', 'package.json'});
      final ids = registry.detect(app).map((s) => s.id).toSet();
      expect(ids, {StackId.cdk, StackId.node});
      final cdk = registry.byId(StackId.cdk)!;
      expect(cdk.commandFor(app), isNull);
      expect(cdk.artifacts.map((a) => a.relative), ['cdk.out']);
    });

    test('Pixi environments are opt-in, and .pixi/config.toml is kept', () {
      // The planner runs a clean command without asking for an opt-in, so
      // `pixi clean` must not be wired up as one.
      final pixi = registry.byId(StackId.pixi)!;
      expect(pixi.commandFor(listing(files: {'pixi.toml'})), isNull);
      expect(pixi.artifacts.map((a) => a.risk).toSet(), {
        CleanRisk.dependencies,
      });
      expect(pixi.artifacts.map((a) => a.relative), [
        '.pixi/envs',
        '.pixi/solve-group-envs',
      ]);
    });

    test('a bare Project.toml is not assumed to be Julia', () {
      final ids = registry
          .detect(listing(files: {'Project.toml'}))
          .map((s) => s.id)
          .toSet();
      expect(ids, isNot(contains(StackId.julia)));
    });

    test('a bare DESCRIPTION file is not assumed to be an R package', () {
      final ids = registry
          .detect(listing(files: {'DESCRIPTION'}))
          .map((s) => s.id)
          .toSet();
      expect(ids, isNot(contains(StackId.rlang)));
    });

    test('tools.deps has no clean command to run, Leiningen does', () {
      final clojure = registry.byId(StackId.clojure)!;
      expect(clojure.commandFor(listing(files: {'deps.edn'})), isNull);
      expect(
        clojure.commandFor(listing(files: {'project.clj'})),
        const CleanCommand('lein', ['clean']),
      );
    });

    test('flutter and dart are mutually exclusive', () {
      final flutterApp = listing(files: {'pubspec.yaml'}, dirs: {'android'});
      final ids = registry.detect(flutterApp).map((s) => s.id).toSet();
      expect(ids, contains(StackId.flutter));
      expect(ids, isNot(contains(StackId.dart)));
    });

    test(
      'reports every stack in a polyglot project, highest priority first',
      () {
        // A Flutter app with a native Gradle build and a Rust FFI crate.
        final polyglot = listing(
          files: {'pubspec.yaml', 'build.gradle', 'Cargo.toml', 'Makefile'},
          dirs: {'android', 'ios'},
        );
        final ids = registry.detect(polyglot).map((s) => s.id).toList();

        expect(
          ids,
          containsAll([
            StackId.flutter,
            StackId.gradle,
            StackId.rust,
            StackId.make,
          ]),
        );
        expect(ids.first, StackId.flutter, reason: 'highest priority leads');
      },
    );

    test('an empty directory matches nothing', () {
      expect(registry.detect(listing()), isEmpty);
      expect(registry.isProjectRoot(listing()), isFalse);
    });

    test('a directory holding only source files is not a project root', () {
      expect(
        registry.isProjectRoot(listing(files: {'main.rs', 'README.md'})),
        isFalse,
      );
    });
  });

  group('clean command resolution', () {
    test('prefers the gradle wrapper over a global gradle', () {
      final withWrapper = listing(files: {'build.gradle', 'gradlew'});
      expect(
        gradleFor(registry, withWrapper),
        const CleanCommand('./gradlew', ['clean']),
      );
      expect(
        gradleFor(registry, listing(files: {'build.gradle'})),
        const CleanCommand('gradle', ['clean']),
      );
    });

    test('prefers the maven wrapper over a global mvn', () {
      expect(
        registry
            .byId(StackId.maven)!
            .commandFor(listing(files: {'pom.xml', 'mvnw'})),
        const CleanCommand('./mvnw', ['clean']),
      );
    });

    test('picks the node package manager named by the lockfile', () {
      const manifest = '{"scripts": {"clean": "rm -rf dist"}}';
      final node = registry.byId(StackId.node)!;
      String managerFor(Set<String> lockfiles) => node
          .commandFor(
            onDisk({
              'package.json': manifest,
              for (final lock in lockfiles) lock: '',
            }),
          )!
          .executable;

      expect(managerFor({'pnpm-lock.yaml'}), 'pnpm');
      expect(managerFor({'yarn.lock'}), 'yarn');
      expect(managerFor({'bun.lockb'}), 'bun');
      expect(managerFor({'package-lock.json'}), 'npm');
      expect(
        managerFor({}),
        'npm',
        reason: 'npm is the ecosystem default when no lockfile is present',
      );
    });

    /// `npm run clean` in a package that declares no such script exits 1 with
    /// `Missing script: "clean"`, which the report showed as a failed clean.
    test('node offers a clean only when the package declares one', () {
      final node = registry.byId(StackId.node)!;
      expect(
        node.commandFor(onDisk({'package.json': '{"dependencies": {}}'})),
        isNull,
      );
      expect(node.commandFor(onDisk({'package.json': 'not json'})), isNull);
      expect(
        node.commandFor(listing(files: {'package.json'})),
        isNull,
        reason: 'an unreadable package.json cannot promise a clean script',
      );
    });

    /// A Makefile need not define `clean`, and an Autotools tree loses its
    /// generated Makefile to the first `distclean` — both used to be reported
    /// as failures reading ``No rule to make target``.
    test('make offers a target only when the Makefile declares it', () {
      final make = registry.byId(StackId.make)!;
      expect(
        make.commandFor(onDisk({'Makefile': 'all:\n\tcc x.c\nclean:\n'})),
        const CleanCommand('make', ['clean']),
      );
      expect(make.commandFor(onDisk({'Makefile': 'all:\n\tcc x.c\n'})), isNull);

      final autotools = registry.byId(StackId.autotools)!;
      expect(
        autotools.commandFor(
          onDisk({'configure.ac': '', 'Makefile': 'distclean: clean\n'}),
        ),
        const CleanCommand('make', ['distclean']),
      );
      expect(
        autotools.commandFor(onDisk({'configure.ac': ''})),
        isNull,
        reason: 'no Makefile means configure has not run, or distclean has',
      );
    });

    test('python offers a clean only when setuptools can provide one', () {
      final python = registry.byId(StackId.python)!;
      expect(
        python.commandFor(listing(files: {'setup.py'})),
        const CleanCommand('python3', ['setup.py', 'clean', '--all']),
      );
      expect(python.commandFor(listing(files: {'pyproject.toml'})), isNull);
    });

    test('stacks with a fixed command ignore directory contents', () {
      expect(
        registry.byId(StackId.rust)!.commandFor(listing()),
        const CleanCommand('cargo', ['clean']),
      );
    });
  });

  group('registry invariants', () {
    test('stack ids are unique', () {
      final ids = kStacks.map((s) => s.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('every StackId in the enum is registered', () {
      final registered = kStacks.map((s) => s.id).toSet();
      expect(
        StackId.values.toSet().difference(registered),
        // `custom` is the one id with no built-in definition: it belongs to
        // whatever profiles the user has written, which are merged in at
        // runtime by `StackRegistry.withCustom`. `docker` is a global cache
        // only (see global_caches.dart), never something found in a project.
        {StackId.custom, StackId.docker, StackId.ollama},
        reason: 'an enum value without a definition can never be detected',
      );
    });

    test('no built-in stack claims the id reserved for user profiles', () {
      expect(kStacks.map((s) => s.id), isNot(contains(StackId.custom)));
    });

    test('every stack has either a clean command or artifact paths', () {
      for (final stack in kStacks) {
        final hasCommand =
            stack.cleanCommand != null || stack.resolveCleanCommand != null;
        expect(
          hasCommand || stack.artifacts.isNotEmpty,
          isTrue,
          reason: '${stack.displayName} can neither clean nor delete anything',
        );
      }
    });

    test(
      'no artifact path is absolute, a glob, or escapes the project root',
      () {
        for (final stack in kStacks) {
          for (final artifact in stack.artifacts) {
            expect(artifact.relative, isNot(startsWith('/')));
            expect(artifact.relative, isNot(contains('..')));
            expect(artifact.relative, isNot(contains('*')));
            expect(artifact.relative, isNot(contains('?')));
            expect(artifact.relative, isNotEmpty);
          }
        }
      },
    );

    test('dependency directories are never marked as plain build output', () {
      // node_modules and venvs cost real time to restore; they must stay behind
      // the opt-in gate.
      const mustBeOptIn = {
        'node_modules',
        '.venv',
        'venv',
        'deps',
        'vendor/bundle',
        'Pods',
      };
      for (final stack in kStacks) {
        for (final artifact in stack.artifacts) {
          if (mustBeOptIn.contains(artifact.relative)) {
            expect(
              artifact.risk,
              CleanRisk.dependencies,
              reason: '${artifact.relative} in ${stack.displayName}',
            );
          }
        }
      }
    });

    test('Bazel is only ever cleaned by its own command', () {
      // `bazel-out` and its siblings are symlinks into an output base under
      // the user's cache directory. Deleting the link frees nothing and
      // breaks the workspace, so there must be no artifact path to tempt the
      // raw-deletion fallback.
      expect(registry.byId(StackId.bazel)!.artifacts, isEmpty);
      expect(registry.byId(StackId.bazel)!.cleanCommand, isNotNull);
    });

    test('the Tier-2 matrix is actually registered', () {
      // The plan promises these by name; a typo in the registry list would
      // otherwise go unnoticed until someone wondered why their Haskell
      // project was never found.
      const promised = {
        StackId.bazel,
        StackId.meson,
        StackId.ninja,
        StackId.autotools,
        StackId.conan,
        StackId.vcpkg,
        StackId.platformio,
        StackId.haskell,
        StackId.cabal,
        StackId.sbt,
        StackId.clojure,
        StackId.erlang,
        StackId.ocaml,
        StackId.gleam,
        StackId.nim,
        StackId.crystal,
        StackId.dlang,
        StackId.fortran,
        StackId.ada,
        StackId.deno,
        StackId.composer,
        StackId.terraform,
        StackId.unity,
        StackId.godot,
        StackId.julia,
        StackId.rlang,
        StackId.perl,
        StackId.elm,
        StackId.monorepoCache,
        StackId.cocoapods,
        StackId.unreal,
        StackId.purescript,
        StackId.latex,
        StackId.jupyter,
        StackId.foundry,
        StackId.cdk,
        StackId.pixi,
      };
      expect(promised.difference(kStacks.map((s) => s.id).toSet()), isEmpty);
    });

    test('every stack declares a display name and at least one marker', () {
      for (final stack in kStacks) {
        expect(stack.displayName, isNotEmpty);
        expect(
          stack.markers,
          isNotEmpty,
          reason: '${stack.id} is undetectable',
        );
      }
    });
  });
}

CleanCommand? gradleFor(StackRegistry registry, DirListing listing) =>
    registry.byId(StackId.gradle)!.commandFor(listing);
