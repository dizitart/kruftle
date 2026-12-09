// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../l10n/app_localizations.dart';
import '../../core/scan/sizer.dart';
import '../state/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Preferences key set the moment the star card first appears.
const kStarPromptShownKey = 'star_prompt_shown';

/// 1 GiB, in the same binary units [formatBytes] prints.
const kStarPromptMinBytes = 1024 * 1024 * 1024;

const kRepoUrl = 'https://github.com/dizitart/kruftle';

/// Whether a clean that freed [bytesFreed] earns the one-time star card.
bool shouldShowStarPrompt({
  required int bytesFreed,
  required bool alreadyShown,
}) => !alreadyShown && bytesFreed >= kStarPromptMinBytes;

String starPromptShareText(int bytes) =>
    'Kruftle freed ${formatBytes(bytes)} of old build folders on my machine: '
    'https://kruftle.dizitart.com/?ref=share';

/// A one-time card on the report: shown once per install, after the first
/// clean that frees at least 1 GiB. The flag is written as soon as the card
/// is decided on, so ignoring it counts as having seen it. No network use
/// beyond the browser link the user taps.
class StarPromptCard extends ConsumerStatefulWidget {
  const StarPromptCard({super.key, required this.bytesFreed});

  final int bytesFreed;

  @override
  ConsumerState<StarPromptCard> createState() => _StarPromptCardState();
}

class _StarPromptCardState extends ConsumerState<StarPromptCard> {
  late bool _visible;

  @override
  void initState() {
    super.initState();
    final preferences = ref.read(sharedPreferencesProvider);
    _visible = shouldShowStarPrompt(
      bytesFreed: widget.bytesFreed,
      alreadyShown: preferences.getBool(kStarPromptShownKey) ?? false,
    );
    if (_visible) preferences.setBool(kStarPromptShownKey, true);
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final l = L.of(context);
    final size = formatBytes(widget.bytesFreed);

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 16, 22, 16),
          child: Row(
            children: [
              Icon(Icons.star_outline_rounded, color: context.freed),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.starPromptTitle(size),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      l.starPromptBody,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.tonal(
                onPressed: () => launchUrl(
                  Uri.parse(kRepoUrl),
                  mode: LaunchMode.externalApplication,
                ),
                child: Text(l.starPromptStar),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(text: starPromptShareText(widget.bytesFreed)),
                  );
                  if (context.mounted) showToast(context, l.starPromptCopied);
                },
                child: Text(l.starPromptCopy),
              ),
              const SizedBox(width: 4),
              TextButton(
                onPressed: () => setState(() => _visible = false),
                child: Text(l.starPromptClose),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
