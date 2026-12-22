import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/settings_provider.dart';
import '../services/app_updater_service.dart';
import '../services/device_action_service.dart';
import '../services/secret_store_service.dart';
import '../services/voice_service.dart';
import '../services/wake_word_service.dart';
import '../theme/app_colors.dart';
import '../widgets/iky_motion.dart';
import '../widgets/pressable.dart';
import 'memory_screen.dart';
import 'help_feedback_screen.dart';
import 'settings_sub_screens.dart';

/// Clean grouped Settings hub (Phase 3): opens lightweight sub-screens with
/// collapsing large titles and preserved scroll positions.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  String _themeLabel(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return 'Light';
      case ThemeMode.dark:
        return 'Dark';
      case ThemeMode.system:
        return 'System';
    }
  }

  Widget _hubRow({
    required BuildContext context,
    required IkyPalette pal,
    required IconData icon,
    required Color iconBg,
    required Color iconColor,
    required String title,
    required String subtitle,
    bool showBadge = false,
    required WidgetBuilder destination,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: pal.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: pal.border),
      ),
      child: Pressable(
        onTap: () => Navigator.of(context).push(
          IkyRoute.push(context, Builder(builder: destination)),
        ),
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 20, color: iconColor),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: pal.textPrimary,
                            ),
                          ),
                        ),
                        if (showBadge) ...[
                          const SizedBox(width: 8),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: AppColors.danger,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: pal.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: pal.textTertiary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = IkyPalette.of(context);
    final userName =
        context.select<SettingsProvider, String>((s) => s.userName.trim());
    final themeMode =
        context.select<SettingsProvider, ThemeMode>((s) => s.themeMode);
    final use24h =
        context.select<SettingsProvider, bool>((s) => s.use24HourFormat);
    final appLock =
        context.select<SettingsProvider, bool>((s) => s.appLockEnabled);
    final voiceName =
        context.select<VoiceService, String>((v) => v.selectedVoiceProfile.name);
    final hasVoiceKey =
        context.select<VoiceService, bool>((v) => v.hasVoiceKey);
    final hasGemini = context.select<SecretStoreService?, bool>(
      (s) => s?.hasGemini ?? false,
    );
    final emailConnected =
        context.select<SettingsProvider, bool>((s) => s.emailConnected);
    final calConnected =
        context.select<SettingsProvider, bool>((s) => s.calendarConnected);
    final lockActive = context.select<DeviceActionService?, bool>(
      (d) => d?.deviceAdminActive ?? false,
    );
    final wakeStatus = context.select<WakeWordService?, String>(
      (w) => w?.statusLabel ?? 'Off',
    );
    final updater = context.watch<AppUpdaterService?>();

    final connCount = [hasGemini, hasVoiceKey, emailConnected, calConnected]
        .where((e) => e)
        .length;

    return Scaffold(
      backgroundColor: pal.bg,
      body: CustomScrollView(
        key: const PageStorageKey<String>('settings_hub_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          ikyLargeSliverAppBar(pal: pal, title: 'Settings'),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 40),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                settingsSectionTitle(pal, 'Personal'),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.person_outline_rounded,
                  iconBg: pal.tealTint,
                  iconColor: pal.textPrimary,
                  title: 'Profile',
                  subtitle: userName.isNotEmpty
                      ? '$userName · Briefing & reminders'
                      : 'Name, briefing time & reminders',
                  destination: (_) => const ProfileSettingsScreen(),
                ),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.record_voice_over_outlined,
                  iconBg: pal.yellowTint,
                  iconColor: pal.textPrimary,
                  title: 'Voice',
                  subtitle: hasVoiceKey
                      ? '$voiceName · ElevenLabs active'
                      : '$voiceName · Text-only mode',
                  destination: (_) => const VoiceSettingsScreen(),
                ),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.psychology_alt_outlined,
                  iconBg: pal.purpleTint,
                  iconColor: pal.textPrimary,
                  title: 'Memory',
                  subtitle: 'Manage what Iky remembers',
                  destination: (_) => const MemoryScreen(),
                ),
                const SizedBox(height: 14),
                settingsSectionTitle(pal, 'Accounts & System'),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.hub_outlined,
                  iconBg: pal.tealTint,
                  iconColor: pal.textPrimary,
                  title: 'Connections',
                  subtitle: '$connCount of 4 connected · AI, voice, email, calendar',
                  destination: (_) => const ConnectionsSettingsScreen(),
                ),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.notifications_none_rounded,
                  iconBg: pal.coralTint,
                  iconColor: pal.textPrimary,
                  title: 'Notifications & Reminders',
                  subtitle: 'Permissions & 1-min reminder test',
                  destination: (_) => const NotificationsSettingsScreen(),
                ),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.phonelink_lock_rounded,
                  iconBg: pal.purpleTint,
                  iconColor: pal.textPrimary,
                  title: 'Device actions',
                  subtitle: lockActive
                      ? 'Screen lock enabled · Uninstall help'
                      : 'Screen lock permission · Off',
                  destination: (_) => const DeviceActionsSettingsScreen(),
                ),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.hearing_rounded,
                  iconBg: pal.tealTint,
                  iconColor: pal.textPrimary,
                  title: 'Hey Iky wake word',
                  subtitle: 'Optional hands-free wake · $wakeStatus',
                  destination: (_) => const WakeWordSettingsScreen(),
                ),
                const SizedBox(height: 14),
                settingsSectionTitle(pal, 'Preferences & Safety'),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.palette_outlined,
                  iconBg: pal.yellowTint,
                  iconColor: pal.textPrimary,
                  title: 'Appearance',
                  subtitle:
                      '${_themeLabel(themeMode)} · ${use24h ? '24-hour' : '12-hour'} clock',
                  destination: (_) => const AppearanceSettingsScreen(),
                ),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.lock_outline_rounded,
                  iconBg: pal.purpleTint,
                  iconColor: pal.textPrimary,
                  title: 'Privacy & Data',
                  subtitle: appLock
                      ? 'App Lock on · Clear or erase data'
                      : 'App Lock, sharing summary & data',
                  destination: (_) => const PrivacySettingsScreen(),
                ),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.help_outline_rounded,
                  iconBg: pal.tealTint,
                  iconColor: pal.textPrimary,
                  title: 'Help & feedback',
                  subtitle: 'Report a bug, slow reply, or share an idea',
                  destination: (_) => const HelpFeedbackScreen(),
                ),
                _hubRow(
                  context: context,
                  pal: pal,
                  icon: Icons.system_update_outlined,
                  iconBg: pal.cardSubtle,
                  iconColor: pal.textPrimary,
                  title: 'Updates & About',
                  subtitle: updater != null && updater.hasAvailableUpdate
                      ? 'Update available: v${updater.latestRelease?.version ?? ''}'
                      : 'Version ${updater?.currentVersion ?? '2.0.7'} · Check for updates',
                  showBadge: updater?.showSettingsDot ?? false,
                  destination: (_) => const UpdatesAboutScreen(),
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}
