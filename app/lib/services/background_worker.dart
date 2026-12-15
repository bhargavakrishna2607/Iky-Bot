import 'package:flutter/foundation.dart';
import 'package:workmanager/workmanager.dart';
import 'alarm_audio_service.dart';
import 'app_updater_service.dart';
import 'email_service.dart';
import 'google_auth_service.dart';
import 'local_db_service.dart';
import 'local_notification_service.dart';
import 'safe_logger.dart';
import 'secret_store_service.dart';

const String ikyEmailPollUniqueName = 'iky_periodic_email_poll';
const String ikyEmailPollTaskName = 'pollNewEmails';
const String ikyUpdateCheckUniqueName = 'iky_periodic_update_check';
const String ikyUpdateCheckTaskName = 'checkAppUpdates';
const String ikyReconcileUniqueName = 'iky_daily_reconcile';
const String ikyReconcileTaskName = 'reconcileAlarms';

@pragma('vm:entry-point')
void ikyCallbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    try {
      if (taskName == ikyReconcileTaskName) {
        final db = LocalDbService();
        try {
          await db.initialize();
          await AlarmAudioService.reconcileWithDatabase(db);
        } finally {
          await db.close();
        }
        return true;
      }
      if (taskName == ikyUpdateCheckTaskName) {
        final localNotif = LocalNotificationService();
        await localNotif.initialize(requestPermissions: false);
        final updater = AppUpdaterService();
        await updater.initialize();
        await updater.checkForUpdates(
          forceRefresh: true,
          notificationService: localNotif,
        );
        return true;
      }

      // 1. Reminder safety-net check: fires any due reminder missed by OS doze
      await AlarmAudioService.checkDueSafetyNet();

      if (taskName == ikyEmailPollTaskName) {
        final secrets = SecretStoreService();
        await secrets.initialize();
        if (!secrets.hasGmail) {
          return true;
        }

        final db = LocalDbService(secrets: secrets);
        try {
          await db.initialize();
          final tasks = await db.listTasks(status: 'active');
          final emailTasks = tasks
              .where((t) =>
                  t.triggerType == 'event' || t.scheduleType == 'email_arrival')
              .toList();
          if (emailTasks.isEmpty) {
            return true;
          }

          final googleAuth = GoogleAuthService(secrets);
          if (secrets.hasGoogleAuth) {
            await googleAuth.restoreSessionSilently();
          }
          final emailService = EmailService(secrets, googleAuth: googleAuth);
          final unread = await emailService.readUnreadEmails(maxResults: 8);
          final localNotif = LocalNotificationService();
          await localNotif.initialize(requestPermissions: false);

          for (final email in unread) {
            final msgId = (email['id'] ?? '').toString();
            if (msgId.isEmpty || await db.isEmailProcessed(msgId)) {
              continue;
            }
            await db.markEmailProcessed(msgId);
            final sender = (email['sender'] ?? 'New sender').toString();
            final subject = (email['subject'] ?? 'New unread email').toString();
            for (final task in emailTasks) {
              await localNotif.showNow(
                id: msgId.hashCode,
                title: 'New Email',
                body: 'From $sender: $subject',
                payload: 'email:${task.id}',
              );
              await db.markTaskRan(
                task.id,
                caller: 'BackgroundWorker.emailPoll',
              );
            }
          }
        } finally {
          await db.close();
        }
      }
    } catch (e) {
      SafeLogger.warn('BackgroundWorker', 'error: ${e.runtimeType}');
    }
    return Future.value(true);
  });
}

class BackgroundWorkerService {
  static Future<void> initializeAndSchedule() async {
    if (kIsWeb) return;
    try {
      await Workmanager().initialize(
        ikyCallbackDispatcher,
      );
      await Workmanager().registerPeriodicTask(
        ikyEmailPollUniqueName,
        ikyEmailPollTaskName,
        frequency: const Duration(minutes: 15),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
      await Workmanager().registerPeriodicTask(
        ikyUpdateCheckUniqueName,
        ikyUpdateCheckTaskName,
        frequency: const Duration(hours: 12),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
      await Workmanager().registerPeriodicTask(
        ikyReconcileUniqueName,
        ikyReconcileTaskName,
        frequency: const Duration(hours: 24),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
    } catch (e) {
      SafeLogger.warn('Workmanager', 'init skipped: ${e.runtimeType}');
    }
  }

  static Future<void> cancelAll() async {
    if (kIsWeb) return;
    try {
      await Workmanager().cancelAll();
    } catch (_) {}
  }
}
