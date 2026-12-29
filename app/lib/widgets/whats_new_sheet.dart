import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import '../theme/app_colors.dart';
import 'iky_logo.dart';
import 'iky_motion.dart';

class WhatsNewHighlight {
  final String id;
  final String iconKey;
  final String title;
  final String description;
  final String? tryItLabel;
  final String? tryItAction;

  const WhatsNewHighlight({
    required this.id,
    required this.iconKey,
    required this.title,
    required this.description,
    this.tryItLabel,
    this.tryItAction,
  });

  factory WhatsNewHighlight.fromJson(Map<String, dynamic> json) {
    return WhatsNewHighlight(
      id: (json['id'] ?? '').toString(),
      iconKey: (json['icon'] ?? 'sparkles').toString(),
      title: (json['title'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      tryItLabel: json['tryItLabel']?.toString(),
      tryItAction: json['tryItAction']?.toString(),
    );
  }

  IconData get iconData {
    switch (iconKey) {
      case 'mic':
        return Icons.mic_rounded;
      case 'edit':
        return Icons.edit_note_rounded;
      case 'notifications':
        return Icons.notifications_active_rounded;
      case 'bolt':
        return Icons.bolt_rounded;
      case 'lock':
        return Icons.lock_outline_rounded;
      case 'hearing':
        return Icons.hearing_rounded;
      case 'waveform':
        return Icons.graphic_eq_rounded;
      case 'chat':
        return Icons.feedback_rounded;
      case 'settings':
        return Icons.tune_rounded;
      case 'download':
        return Icons.system_update_rounded;
      default:
        return Icons.auto_awesome_rounded;
    }
  }
}

class WhatsNewManifest {
  final String version;
  final String title;
  final List<WhatsNewHighlight> highlights;

  const WhatsNewManifest({
    required this.version,
    required this.title,
    required this.highlights,
  });

  static WhatsNewManifest parseJson(String raw) {
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final list = (decoded['highlights'] as List<dynamic>? ?? [])
        .whereType<Map>()
        .map((m) => WhatsNewHighlight.fromJson(Map<String, dynamic>.from(m)))
        .where((h) => h.title.isNotEmpty)
        .toList();
    return WhatsNewManifest(
      version: (decoded['version'] ?? '2.2.5').toString(),
      title: (decoded['title'] ?? "What's new in 2.2.5").toString(),
      highlights: list,
    );
  }

  static Future<WhatsNewManifest> loadBundled() async {
    try {
      final raw = await rootBundle.loadString('assets/whats_new.json');
      return parseJson(raw);
    } catch (_) {
      return const WhatsNewManifest(
        version: '2.2.5',
        title: "What's new in 2.2.5",
        highlights: [
          WhatsNewHighlight(
            id: 'reliable_local_db',
            iconKey: 'check',
            title: 'Reliable saved tasks & reminders',
            description:
                'Background sync and reminder actions now use separate database connections so they can no longer close the app database while you are asking about your tasks.',
          ),
          WhatsNewHighlight(
            id: 'safe_reopen_friendly_errors',
            iconKey: 'sparkles',
            title: 'Automatic safe recovery & clearer errors',
            description:
                'If the database handle ever closes unexpectedly, Iky reopens it safely in place without touching your data and shows friendly messages instead of raw error codes.',
          ),
        ],
      );
    }
  }
}

Future<void> showWhatsNewFullScreenSheet(
  BuildContext context, {
  WhatsNewManifest? manifest,
  void Function(String action)? onTryItAction,
}) async {
  final loaded = manifest ?? await WhatsNewManifest.loadBundled();
  if (!context.mounted) return;
  await Navigator.of(context, rootNavigator: true).push<void>(
    IkyRoute.push(
      context,
      WhatsNewScreen(
        manifest: loaded,
        onTryItAction: onTryItAction,
      ),
    ),
  );
}

class WhatsNewScreen extends StatefulWidget {
  final WhatsNewManifest manifest;
  final void Function(String action)? onTryItAction;

  const WhatsNewScreen({
    super.key,
    required this.manifest,
    this.onTryItAction,
  });

  @override
  State<WhatsNewScreen> createState() => _WhatsNewScreenState();
}

class _WhatsNewScreenState extends State<WhatsNewScreen> {
  late final PageController _pageCtrl;
  int _pageIndex = 0;

  @override
  void initState() {
    super.initState();
    _pageCtrl = PageController();
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final items = widget.manifest.highlights;
    final total = items.isEmpty ? 1 : items.length;
    final isLast = _pageIndex >= total - 1;

    return Scaffold(
      backgroundColor: pal.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
              child: Row(
                children: [
                  const IkyLogo(size: 28),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      "What's new in ${widget.manifest.version}",
                      maxLines: 2,
                      softWrap: true,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: pal.textPrimary,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('Skip'),
                  ),
                ],
              ),
            ),
            if (widget.manifest.title.trim().isNotEmpty &&
                widget.manifest.title.trim().toLowerCase() !=
                    "what's new in ${widget.manifest.version}".toLowerCase())
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    widget.manifest.title,
                    maxLines: 3,
                    softWrap: true,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.35,
                      color: pal.textSecondary,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: items.isEmpty
                  ? Center(
                      child: Text(
                        'Improvements and bug fixes in ${widget.manifest.version}.',
                        style: TextStyle(color: pal.textSecondary),
                      ),
                    )
                  : PageView.builder(
                      controller: _pageCtrl,
                      itemCount: items.length,
                      onPageChanged: (idx) => setState(() => _pageIndex = idx),
                      itemBuilder: (ctx, idx) {
                        final item = items[idx];
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(28, 24, 28, 20),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                width: 88,
                                height: 88,
                                decoration: BoxDecoration(
                                  color: pal.tealTint,
                                  borderRadius: BorderRadius.circular(28),
                                  border: Border.all(
                                    color: AppColors.pastelTeal
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                child: Icon(
                                  item.iconData,
                                  size: 42,
                                  color: pal.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 28),
                              Text(
                                item.title,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 23,
                                  fontWeight: FontWeight.w700,
                                  color: pal.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                item.description,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  height: 1.48,
                                  color: pal.textSecondary,
                                ),
                              ),
                              if (item.tryItAction != null &&
                                  item.tryItAction!.isNotEmpty &&
                                  widget.onTryItAction != null) ...[
                                const SizedBox(height: 24),
                                OutlinedButton.icon(
                                  onPressed: () {
                                    Navigator.of(context).maybePop();
                                    widget.onTryItAction!(item.tryItAction!);
                                  },
                                  icon: const Icon(
                                    Icons.arrow_forward_rounded,
                                    size: 18,
                                  ),
                                  label: Text(item.tryItLabel ?? 'Try it'),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(total, (i) {
                      final active = i == _pageIndex;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        width: active ? 22 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: active
                              ? pal.pillBg
                              : pal.border.withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(6),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      if (!isLast)
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () {
                              _pageCtrl.nextPage(
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOutCubic,
                              );
                            },
                            child: const Text('Next'),
                          ),
                        ),
                      if (!isLast) const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton(
                          onPressed: () => Navigator.of(context).maybePop(),
                          child: Text(isLast ? 'Got it' : 'Got it'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
