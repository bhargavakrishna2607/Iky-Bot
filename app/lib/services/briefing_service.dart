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

  static final RegExp _urgentEmailRx = RegExp(
    r'\b(urgent|asap|action required|deadline|due today|overdue|invoice|payment|interview|exam|flight|otp|verification|approval|meeting|reschedule)\b',
    caseSensitive: false,
  );
  static final RegExp _lowSignalEmailRx = RegExp(
    r'\b(newsletter|digest|unsubscribe|promo|promotion|sale|discount|deal|offer|marketing|webinar|weekly roundup)\b',
    caseSensitive: false,
  );

  /// Scores unread emails so urgent/actionable mail surfaces before newsletters.
  static int scoreEmailUrgency(Map<String, dynamic> mail) {
    final subject = (mail['subject'] ?? '').toString();
    final snippet = (mail['snippet'] ?? '').toString();
    final combined = '$subject $snippet';
    int score = 10;
    if (_urgentEmailRx.hasMatch(combined)) score += 30;
    if (RegExp(r'\b(re:|fwd:)\b', caseSensitive: false).hasMatch(subject)) {
      score += 8;
    }
    if (_lowSignalEmailRx.hasMatch(combined)) score -= 20;
    return score;
  }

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
        unread = await _email.readUnreadEmails(maxResults: 8);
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

    // Prioritize urgent unread emails and drop low-signal promos when urgent mail exists.
    final rankedUnread = List<Map<String, dynamic>>.from(unread)
      ..sort((a, b) => scoreEmailUrgency(b).compareTo(scoreEmailUrgency(a)));
    final topEmail = rankedUnread.isNotEmpty ? rankedUnread.first : null;
    final topEmailUrgent =
        topEmail != null && scoreEmailUrgency(topEmail) >= 35;

    // Prioritize upcoming calendar events today (don't read already-ended meetings as "next").
    final upcomingAgenda = <Map<String, dynamic>>[];
    for (final evt in agenda) {
      final startMins =
          parseMinutesOfDay((evt['start_time'] ?? '').toString());
      if (startMins == null || startMins >= nowMinutes - 15) {
        upcomingAgenda.add(evt);
      }
    }
    final activeAgenda =
        upcomingAgenda.isNotEmpty ? upcomingAgenda : <Map<String, dynamic>>[];

    final items = <BriefingItem>[];
    for (final todo in overdueTodos.take(2)) {
      items.add(BriefingItem(
        title: todo.title,
        time: 'Overdue',
        category: 'todo',
        priority: 'urgent',
      ));
    }
    if (topEmail != null && topEmailUrgent) {
      final subj = (topEmail['subject'] ?? '').toString().trim();
      final sender = (topEmail['sender'] ?? '').toString().trim();
      items.add(BriefingItem(
        title:
            "Email: ${subj.isNotEmpty ? subj : '(No subject)'}${sender.isNotEmpty ? ' from $sender' : ''}",
        time: 'Priority',
        category: 'email',
        priority: 'urgent',
      ));
    }
    for (final evt in activeAgenda.take(3)) {
      items.add(BriefingItem(
        title: (evt['title'] ?? 'Event').toString(),
        time: TimeFormatter.formatEmbeddedTimes(
          (evt['start_time'] ?? '').toString(),
        ),
        category: 'calendar',
        priority: evt == activeAgenda.first ? 'next' : 'today',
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
    for (final mail in rankedUnread.take(2)) {
      if (topEmailUrgent && mail == topEmail) continue;
      final subj = (mail['subject'] ?? '').toString().trim();
      final sender = (mail['sender'] ?? '').toString().trim();
      items.add(BriefingItem(
        title:
            "Email: ${subj.isNotEmpty ? subj : '(No subject)'}${sender.isNotEmpty ? ' from $sender' : ''}",
        time: (mail['date'] ?? '').toString(),
        category: 'email',
        priority: 'inbox',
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
    } else if (activeAgenda.isNotEmpty) {
      final firstTitle = (activeAgenda.first['title'] ?? 'an event').toString();
      final firstTime = TimeFormatter.formatEmbeddedTimes(
        (activeAgenda.first['start_time'] ?? '').toString(),
      );
      parts.add(
        activeAgenda.length == 1
            ? 'You have one event left today: $firstTitle at $firstTime.'
            : 'You have ${activeAgenda.length} events ahead today, next is $firstTitle at $firstTime.',
      );
    } else if (agenda.isNotEmpty) {
      parts.add('Your earlier calendar events are done — the rest of today is open.');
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
    } else if (topEmail != null) {
      final subj = (topEmail['subject'] ?? '').toString().trim();
      final label = subj.isNotEmpty ? subj : 'a new message';
      final urgentNote =
          topEmailUrgent ? 'including a priority message: ' : 'led by ';
      parts.add(
        "Inbox has ${unread.length} unread, $urgentNote$label.",
      );
    } else {
      parts.add('Your inbox is clear.');
    }

    return MorningBriefing(
      greeting: display.isNotEmpty ? 'Hello, $display!' : 'Hello!',
      dateText: DateFormat('EEEE, MMMM d').format(now),
      unreadEmailsCount: unread.length,
      scheduleItemsCount: agenda.length,
      remindersCount: reminders.length + openTodos.length,
      speechText: parts.join(' '),
      items: items,
    );
  }
}
