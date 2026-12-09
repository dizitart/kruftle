// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kruftle/src/ui/localizations.dart';
import 'package:kruftle/src/ui/state/app_state.dart';
import 'package:kruftle/src/ui/theme.dart';
import 'package:kruftle/src/ui/wizard/star_prompt.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const gib = kStarPromptMinBytes;

  Future<void> pumpCard(
    WidgetTester tester,
    SharedPreferences preferences,
    int bytes,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [sharedPreferencesProvider.overrideWithValue(preferences)],
        child: MaterialApp(
          theme: KruftleTheme.dark(),
          localizationsDelegates: kLocalizationsDelegates,
          home: Scaffold(
            body: SizedBox(
              width: 1200,
              child: StarPromptCard(bytesFreed: bytes),
            ),
          ),
        ),
      ),
    );
  }

  test('the rule: at least 1 GiB, and only if never shown', () {
    expect(shouldShowStarPrompt(bytesFreed: gib, alreadyShown: false), isTrue);
    expect(
      shouldShowStarPrompt(bytesFreed: gib - 1, alreadyShown: false),
      isFalse,
    );
    expect(
      shouldShowStarPrompt(bytesFreed: gib * 5, alreadyShown: true),
      isFalse,
    );
  });

  testWidgets('hidden below 1 GiB, and the flag stays unset', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(1400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await pumpCard(tester, preferences, gib - 1);
    expect(find.text('Star on GitHub'), findsNothing);
    expect(preferences.getBool(kStarPromptShownKey), isNull);
  });

  testWidgets('shown at 1 GiB the first time, never again', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(1400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await pumpCard(tester, preferences, gib);
    expect(find.text('Freed 1.0 GiB of old build folders'), findsOneWidget);
    expect(find.text('Copy result'), findsOneWidget);
    expect(preferences.getBool(kStarPromptShownKey), isTrue);

    await pumpCard(tester, preferences, gib * 3);
    expect(find.text('Star on GitHub'), findsNothing);
  });

  testWidgets('Close hides the card', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    tester.view.physicalSize = const Size(1400, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await pumpCard(tester, preferences, gib * 2);
    await tester.tap(find.text('Close'));
    await tester.pump();
    expect(find.text('Star on GitHub'), findsNothing);
  });

  test('share text', () {
    expect(
      starPromptShareText(gib),
      'Kruftle freed 1.0 GiB of old build folders on my machine: '
      'https://kruftle.dizitart.com/?ref=share',
    );
  });
}
