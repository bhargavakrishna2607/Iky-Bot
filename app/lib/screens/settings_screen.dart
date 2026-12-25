import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import '../widgets/settings_components.dart';
import 'help_feedback_screen.dart';
import 'memory_screen.dart';
import 'settings_sub_screens.dart';

/// Redesigned grouped Settings hub (v2.2.0): profile card + calm sections with
/// consistent 56dp rows, status chips, and collapsible large titles.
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

  void _open(BuildContext context, Widget screen) {
    Navigator.of(context).push(IkyRoute.push(context, screen));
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
    final wakeEnabled = context.select<WakeWordService?, bool>(
      (w) => w?.enabled ?? false,
    );
    final updater = context.watch<AppUpdaterService?>();

    final connCount = [hasGemini, hasVoiceKey, emailConnected, calConnected]
        .where((e) => e)
        .length;
    final initial =
        userName.isNotEmpty ? userName.characters.first.toUpperCase() : 'I';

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
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 44),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                // Top Profile Card
                Container(
                  decoration: BoxDecoration(
                    color: pal.card,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: pal.border),
                  ),
                  child: Pressable(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      _open(context, const ProfileSettingsScreen());
                    },
                    borderRadius: BorderRadius.circular(22),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Container(
                            width: 50,
                            height: 50,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [pal.purpleTint, pal.tealTint],
                              ),
                              shape: BoxShape.circle,
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              initial,
                              style: TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                                color: pal.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  userName.isNotEmpty
                                      ? userName
                                      : 'Set up your profile',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                    color: pal.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Name, briefing time & defaults',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: pal.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () =>
                                _open(context, const ProfileSettingsScreen()),
                            child: const Text('Edit'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),

                SettingsSection(
                  title: 'You',
                  children: [
                    SettingsTile(
                      icon: Icons.person_outline_rounded,
                      iconBg: pal.tealTint,
                      title: 'Profile',
                      subtitle: userName.isNotEmpty
                          ? '$userName · Briefing & defaults'
                          : 'Name & briefing time',
                      onTap: () =>
                          _open(context, const ProfileSettingsScreen()),
                    ),
                    SettingsTile(
                      icon: Icons.record_voice_over_outlined,
                      iconBg: pal.yellowTint,
                      title: 'Voice & speech',
                      subtitle: hasVoiceKey
                          ? '$voiceName · Voice & mic'
                          : '$voiceName · Text-only',
                      onTap: () => _open(context, const VoiceSettingsScreen()),
                    ),
                    SettingsTile(
                      icon: Icons.psychology_alt_outlined,
                      iconBg: pal.purpleTint,
                      title: 'Memory',
                      subtitle: 'What Iky remembers',
                      onTap: () => _open(context, const MemoryScreen()),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                SettingsSection(
                  title: 'Accounts',
                  children: [
                    SettingsTile(
                      icon: Icons.hub_outlined,
                      iconBg: pal.tealTint,
                      title: 'Connections',
                      subtitle: 'AI, voice key, email & calendar',
                      trailingChip: StatusChip(
                        label: '$connCount/4',
                        color: connCount >= 1
                            ? AppColors.statusActive
                            : pal.textTertiary,
                      ),
                      onTap: () =>
                          _open(context, const ConnectionsSettingsScreen()),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                SettingsSection(
                  title: 'Alerts',
                  children: [
                    SettingsTile(
                      icon: Icons.notifications_none_rounded,
                      iconBg: pal.coralTint,
                      title: 'Notifications & Reminders',
                      subtitle: 'Alerts, sound health & test reminder',
                      onTap: () =>
                          _open(context, const NotificationsSettingsScreen()),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                SettingsSection(
                  title: 'Controls',
                  children: [
                    SettingsTile(
                      icon: Icons.phonelink_lock_rounded,
                      iconBg: pal.purpleTint,
                      title: 'Lock screen',
                      subtitle: lockActive
                          ? 'Voice screen lock ready'
                          : 'Off · Tap to set up',
                      trailingChip: StatusChip(
                        label: lockActive ? 'On' : 'Off',
                        color: lockActive
                            ? AppColors.statusActive
                            : pal.textTertiary,
                      ),
                      onTap: () =>
                          _open(context, const DeviceActionsSettingsScreen()),
                    ),
                    SettingsTile(
                      icon: Icons.hearing_rounded,
                      iconBg: pal.tealTint,
                      title: '"Hey Iky"',
                      subtitle: 'Hands-free wake word',
                      trailingChip: StatusChip(
                        label: wakeEnabled ? 'On' : 'Off',
                        color: wakeEnabled
                            ? AppColors.statusActive
                            : pal.textTertiary,
                      ),
                      onTap: () =>
                          _open(context, const WakeWordSettingsScreen()),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                SettingsSection(
                  title: 'Look & feel',
                  children: [
                    SettingsTile(
                      icon: Icons.palette_outlined,
                      iconBg: pal.yellowTint,
                      title: 'Appearance',
                      subtitle:
                          '${_themeLabel(themeMode)} · ${use24h ? '24-hour' : '12-hour'} clock',
                      onTap: () =>
                          _open(context, const AppearanceSettingsScreen()),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                SettingsSection(
                  title: 'Safety',
                  children: [
                    SettingsTile(
                      icon: Icons.lock_outline_rounded,
                      iconBg: pal.purpleTint,
                      title: 'Privacy & Data',
                      subtitle: appLock
                          ? 'App Lock on · Sharing & data'
                          : 'App Lock, sharing & data',
                      onTap: () =>
                          _open(context, const PrivacySettingsScreen()),
                    ),
                  ],
                ),
                const SizedBox(height: 18),

                SettingsSection(
                  title: 'Help',
                  children: [
                    SettingsTile(
                      icon: Icons.help_outline_rounded,
                      iconBg: pal.tealTint,
                      title: 'Help & feedback',
                      subtitle: 'Report a problem or suggest an idea',
                      onTap: () => _open(context, const HelpFeedbackScreen()),
                    ),
                    SettingsTile(
                      icon: Icons.system_update_outlined,
                      iconBg: pal.cardSubtle,
                      title: 'Updates & About',
                      subtitle: updater != null && updater.hasAvailableUpdate
                          ? 'Update available: v${updater.latestRelease?.version ?? ''}'
                          : 'Version ${updater?.currentVersion ?? '2.2.0'}',
                      showAlertDot: updater?.showSettingsDot ?? false,
                      onTap: () => _open(context, const UpdatesAboutScreen()),
                    ),
                  ],
                ),
              ]),
            ),
          ),
        ],
      ),
    );
  }
}
