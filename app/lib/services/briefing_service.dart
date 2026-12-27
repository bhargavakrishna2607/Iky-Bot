import 'package:intl/intl.dart';
import '../models/briefing.dart';
import '../utils/time_formatter.dart';
import 'calendar_service.dart';
import 'email_service.dart';
import 'local_db_service.dart';

class BriefingService {
  final LocalDbService _db;
  final EmailService _email;
  final CalendarService _calendar;

  BriefingService(this._db, this._email, this._calendar);

  /// Scores unread emails using the shared [EmailService.classifyEmail] engine
  /// so urgent human messages beat automated updates and promos.
  static int scoreEmailUrgency(Map<String, dynamic> mail) =>
      EmailService.classifyEmail(mail).priorityScore;

  /// Parses common `HH:MM` or `h:mm AM/PM` start time strings into minutes since midnight.
  static int? parseMinutesOfDay(String raw) {
    final s = raw.trim().toLowerCase();
    if (s.isEmpty || s.contains('all day')) return null;
    final m = RegExp(r'\b(\d{1,2}):(\d{2})\s*(am|pm)?\b').firstMatch(s);
    if (m == null) return null;
    var h = int.tryParse(m.group(1)!) ?? 0;
    final min = int.tryParse(m.group(2)!) ?? 0;
    final ap = m.group(3);
    if (ap == 'pm' && h < 12) h += 12;
    if (ap == 'am' && h == 12) h = 0;
    if (h < 0 || h > 23 || min < 0 || min > 59) return null;
    return h * 60 + min;
  }

  Future<MorningBriefing> buildTodayBriefing({
    String userName = '',
    String? spokenName,
    DateTime? nowOverride,
  }) async {
    final now = nowOverride ?? DateTime.now();
    final todayIso = DateFormat('yyyy-MM-dd').format(now);
    final nowMinutes = now.hour * 60 + now.minute;
    final display = userName.trim();
    final spoken =
        (spokenName != null && spokenName.trim().isNotEmpty)
            ? spokenName.trim()
            : display;

    List<Map<String, dynamic>> unread = [];
    List<Map<String, dynamic>> agenda = [];
    final reminders = await _db.listReminders();
    final openTodos = (await _db.listTodos(done: false))
        .where((t) => t.isDueTodayOrOverdue(now))
        .toList();

    if (_email.isConfigured) {
      try {
        unread = await _email.readUnreadEmails(maxResults: 12);
      } catch (_) {}
    }

    if (_calendar.isConfigured) {
      try {
        agenda = await _calendar.getTodayAgenda();
      } catch (_) {}
    }

    // Prioritize overdue to-dos first, then timed today to-dos chronologically.
    final overdueTodos = openTodos
        .where((t) => t.dueDate != null && t.dueDate!.compareTo(todayIso) < 0)
        .toList();
    final todayTodos = openTodos
        .where((t) => t.dueDate == todayIso)
        .toList()
      ..sort((a, b) => (a.dueTime ?? '99:99').compareTo(b.dueTime ?? '99:99'));

    // Classify unread emails: separate important primary mail from promos/newsletters.
    final rankedPrimary = <({Map<String, dynamic> mail, int score, String sender, String subject})>[];
    final rankedAuto = <({Map<String, dynamic> mail, int score, String sender, String subject})>[];
    int promoCount = 0;
    for (final mail in unread) {
      final cls = EmailService.classifyEmail(mail);
      final rawSubj = (mail['subject'] ?? '').toString().trim();
      final cleanSubj = rawSubj.isNotEmpty ? rawSubj : '(No subject)';
      if (cls.category == 'promo') {
        promoCount++;
      } else if (cls.category == 'primary') {
        rankedPrimary.add((
          mail: mail,
          score: cls.priorityScore,
          sender: cls.senderDisplay,
          subject: cleanSubj,
        ));
      } else {
        rankedAuto.add((
          mail: mail,
          score: cls.priorityScore,
          sender: cls.senderDisplay,
          subject: cleanSubj,
        ));
      }
    }
    rankedPrimary.sort((a, b) => b.score.compareTo(a.score));
    rankedAuto.sort((a, b) => b.score.compareTo(a.score));
    final topPrimary = rankedPrimary.isNotEmpty ? rankedPrimary.first : null;
    final topPrimaryUrgent = topPrimary != null && topPrimary.score >= 55;

    // Sort upcoming calendar events chronologically; skip meetings already ended.
    final upcomingAgenda = <Map<String, dynamic>>[];
    for (final evt in agenda) {
      final startMins =
          parseMinutesOfDay((evt['start_time'] ?? '').toString());
      if (startMins == null || startMins >= nowMinutes - 15) {
        upcomingAgenda.add(evt);
      }
    }
    upcomingAgenda.sort((a, b) {
      final ma = parseMinutesOfDay((a['start_time'] ?? '').toString()) ?? 1440;
      final mb = parseMinutesOfDay((b['start_time'] ?? '').toString()) ?? 1440;
      return ma.compareTo(mb);
    });

    final items = <BriefingItem>[];
    for (final todo in overdueTodos.take(2)) {
      items.add(BriefingItem(
        title: todo.title,
        time: 'Overdue',
        category: 'todo',
        priority: 'urgent',
      ));
    }
    if (topPrimary != null && topPrimaryUrgent) {
      items.add(BriefingItem(
        title: 'Email: ${topPrimary.subject} from ${topPrimary.sender}',
        time: 'Priority',
        category: 'email',
        priority: 'urgent',
      ));
    }
    for (final evt in upcomingAgenda.take(3)) {
      items.add(BriefingItem(
        title: (evt['title'] ?? 'Event').toString(),
        time: TimeFormatter.formatEmbeddedTimes(
          (evt['start_time'] ?? '').toString(),
        ),
        category: 'calendar',
        priority: evt == upcomingAgenda.first ? 'next' : 'today',
      ));
    }
    for (final todo in todayTodos.take(3)) {
      items.add(BriefingItem(
        title: todo.title,
        time: todo.dueTime != null
            ? TimeFormatter.formatHhMm(todo.dueTime)
            : 'Today',
        category: 'todo',
        priority: 'today',
      ));
    }
    // List ALL important (primary) unread emails so none are silently hidden.
    for (final entry in rankedPrimary) {
      if (topPrimaryUrgent && entry == topPrimary) continue;
      items.add(BriefingItem(
        title: 'Email: ${entry.subject} from ${entry.sender}',
        time: TimeFormatter.formatFriendlyDateTime(
          (entry.mail['date'] ?? '').toString(),
          now: now,
        ),
        category: 'email',
        priority: entry.score >= 55 ? 'urgent' : 'inbox',
      ));
    }
    for (final rem in reminders.take(2)) {
      items.add(BriefingItem(
        title: (rem['title'] ?? 'Reminder').toString(),
        time: TimeFormatter.formatEmbeddedTimes(
          (rem['due_date'] ?? 'Today').toString(),
        ),
        category: 'reminder',
        priority: 'today',
      ));
    }

    final hour = now.hour;
    final partOfDay =
        hour < 12 ? 'morning' : (hour < 17 ? 'afternoon' : 'evening');
    final intro = spoken.isNotEmpty
        ? 'Good $partOfDay, $spoken.'
        : 'Good $partOfDay.';
    final parts = [intro];

    if (overdueTodos.isNotEmpty) {
      final firstTitle = overdueTodos.first.title;
      parts.add(
        overdueTodos.length == 1
            ? 'First up, $firstTitle is overdue.'
            : 'First up, you have ${overdueTodos.length} overdue items, starting with $firstTitle.',
      );
    }

    if (!_calendar.isConfigured) {
      parts.add('Calendar access is not enabled yet.');
    } else if (upcomingAgenda.isNotEmpty) {
      final firstTitle =
          (upcomingAgenda.first['title'] ?? 'an event').toString();
      final firstTime = TimeFormatter.formatEmbeddedTimes(
        (upcomingAgenda.first['start_time'] ?? '').toString(),
      );
      parts.add(
        upcomingAgenda.length == 1
            ? 'One event left today: $firstTitle at $firstTime.'
            : '${upcomingAgenda.length} events ahead today, next is $firstTitle at $firstTime.',
      );
    } else if (agenda.isNotEmpty) {
      parts.add('Earlier calendar events are done — the rest of today is open.');
    } else {
      parts.add('Your calendar is clear today.');
    }

    if (todayTodos.isNotEmpty) {
      final topTitles = todayTodos.take(2).map((t) => t.title).join(' and ');
      parts.add('On your list today: $topTitles.');
    } else if (overdueTodos.isEmpty && reminders.isNotEmpty) {
      parts.add("Keep in mind: ${reminders.first['title']}.");
    }

    if (!_email.isConfigured) {
      parts.add('Email is not linked yet.');
    } else if (unread.isEmpty) {
      parts.add('Your inbox is clear.');
    } else if (rankedPrimary.isEmpty) {
      final autoText = rankedAuto.isNotEmpty ? ' and automated updates' : '';
      parts.add(
        'Nothing urgent in email — ${unread.length} unread are newsletters$autoText.',
      );
    } else {
      final promoTail = promoCount > 0
          ? ' ($promoCount ${promoCount == 1 ? 'promo' : 'promos'} filtered)'
          : '';
      final urgentLead = topPrimaryUrgent ? 'priority message: ' : '';
      parts.add(
        '${rankedPrimary.length} important unread ${rankedPrimary.length == 1 ? 'email' : 'emails'}$promoTail, topped by $urgentLead${topPrimary!.subject} from ${topPrimary.sender}.',
      );
    }

    return MorningBriefing(
      greeting: display.isNotEmpty ? 'Hello, $display!' : 'Hello!',
      dateText: DateFormat('EEEE, MMMM d').format(now),
      unreadEmailsCount: rankedPrimary.length,
      scheduleItemsCount: agenda.length,
      remindersCount: reminders.length + openTodos.length,
      speechText: parts.join(' '),
      items: items,
    );
  }
}
