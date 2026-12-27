import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Unified 12-hour AM/PM (default) & optional 24-hour time formatting across UI,
/// notifications, chat, briefing, and spoken TTS preprocessing.
class TimeFormatter {
  static bool defaultUse24Hour = false;

  static TimeOfDay? parseTime(String? raw) {
    if (raw == null) return null;
    final clean = raw.trim();
    if (clean.isEmpty) return null;

    final match = RegExp(
      r'\b(\d{1,2}):(\d{2})(?:\s*(am|pm|a\.m\.|p\.m\.))?\b',
      caseSensitive: false,
    ).firstMatch(clean);
    if (match == null) return null;

    var hh = int.tryParse(match.group(1)!) ?? 0;
    final mm = int.tryParse(match.group(2)!) ?? 0;
    final period = (match.group(3) ?? '').toLowerCase();
    if (period.contains('p') && hh < 12) hh += 12;
    if (period.contains('a') && hh == 12) hh = 0;
    if (hh < 0 || hh > 23 || mm < 0 || mm > 59) return null;
    return TimeOfDay(hour: hh, minute: mm);
  }

  static String formatTimeOfDay(TimeOfDay tod, {bool? use24Hour}) {
    final use24 = use24Hour ?? defaultUse24Hour;
    final dt = DateTime(2026, 1, 1, tod.hour, tod.minute);
    return DateFormat(use24 ? 'HH:mm' : 'h:mm a').format(dt);
  }

  /// Formats `"08:30"`, `"14:00"`, `"17:00"`, etc. -> `"8:30 AM"` / `"2:00 PM"`.
  static String formatHhMm(String? raw, {bool? use24Hour}) {
    if (raw == null || raw.trim().isEmpty) return '';
    final tod = parseTime(raw);
    if (tod == null) return raw.trim();
    return formatTimeOfDay(tod, use24Hour: use24Hour);
  }

  /// Replaces embedded HH:MM tokens in a string (like `"Today, 17:00"` or `"08:30"`)
  /// with formatted 12-hour AM/PM (unless 24-hour is enabled).
  static String formatEmbeddedTimes(String input, {bool? use24Hour}) {
    final use24 = use24Hour ?? defaultUse24Hour;
    return input.replaceAllMapped(
      RegExp(
        r'\b([01]?\d|2[0-3]):([0-5]\d)\b(?:\s*(?:am|pm|a\.m\.|p\.m\.))?',
        caseSensitive: false,
      ),
      (m) {
        final raw = m.group(0) ?? '';
        final tod = parseTime(raw);
        if (tod == null) return raw;
        return formatTimeOfDay(tod, use24Hour: use24);
      },
    );
  }

  static DateTime? parseFlexibleDate(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final iso = DateTime.tryParse(s);
    if (iso != null) return iso.toLocal();
    // Handle RFC-2822 email dates, e.g. "Sat, 26 Dec 2026 04:26:00 +0000"
    final rfc = RegExp(
      r'(?:\w+,\s+)?(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{4}|UTC|GMT)?',
      caseSensitive: false,
    ).firstMatch(s);
    if (rfc == null) return null;
    const months = {
      'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
      'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
    };
    final day = int.tryParse(rfc.group(1)!) ?? 1;
    final month = months[rfc.group(2)!.toLowerCase()];
    final year = int.tryParse(rfc.group(3)!) ?? 2026;
    final hh = int.tryParse(rfc.group(4)!) ?? 0;
    final mm = int.tryParse(rfc.group(5)!) ?? 0;
    final ss = int.tryParse(rfc.group(6) ?? '0') ?? 0;
    if (month == null) return null;
    final tzRaw = (rfc.group(7) ?? '').toUpperCase();
    if (tzRaw == 'UTC' || tzRaw == 'GMT') {
      return DateTime.utc(year, month, day, hh, mm, ss).toLocal();
    }
    if (RegExp(r'^[+-]\d{4}$').hasMatch(tzRaw)) {
      final sign = tzRaw.startsWith('-') ? -1 : 1;
      final oh = int.parse(tzRaw.substring(1, 3));
      final om = int.parse(tzRaw.substring(3, 5));
      final offset = Duration(hours: oh, minutes: om) * sign;
      return DateTime.utc(year, month, day, hh, mm, ss).subtract(offset).toLocal();
    }
    return DateTime(year, month, day, hh, mm, ss);
  }

  /// Parses a reminder's due timestamp where date-only values (e.g. "2026-12-26"
  /// or "26 Dec") stay valid through 23:59:59.999 of that local day.
  static DateTime? parseReminderDue(
    String? raw, {
    DateTime? now,
  }) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return null;
    final low = s.toLowerCase();
    if (low == 'today' ||
        low == 'tomorrow' ||
        low == 'upcoming' ||
        low == 'all day') {
      return null;
    }
    final ref = (now ?? DateTime.now()).toLocal();
    // Date-only ISO: YYYY-MM-DD
    final ymdOnly = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(s);
    if (ymdOnly != null) {
      final y = int.tryParse(ymdOnly.group(1)!);
      final m = int.tryParse(ymdOnly.group(2)!);
      final d = int.tryParse(ymdOnly.group(3)!);
      if (y != null && m != null && d != null) {
        return DateTime(y, m, d, 23, 59, 59, 999);
      }
    }
    // Natural date without clock time: "26 Dec", "26 Dec 2026", "Dec 26", "Dec 26, 2026"
    if (!RegExp(r'\d{1,2}:\d{2}').hasMatch(s)) {
      const months = {
        'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
        'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
      };
      final dmy = RegExp(
        r'^(\d{1,2})\s+([A-Za-z]{3,9})(?:,?\s+(\d{4}))?$',
      ).firstMatch(s);
      if (dmy != null) {
        final d = int.tryParse(dmy.group(1)!);
        final m = months[dmy.group(2)!.substring(0, 3).toLowerCase()];
        final y = dmy.group(3) != null ? int.tryParse(dmy.group(3)!) : ref.year;
        if (d != null && m != null && y != null) {
          return DateTime(y, m, d, 23, 59, 59, 999);
        }
      }
      final mdy = RegExp(
        r'^([A-Za-z]{3,9})\s+(\d{1,2})(?:,?\s+(\d{4}))?$',
      ).firstMatch(s);
      if (mdy != null) {
        final m = months[mdy.group(1)!.substring(0, 3).toLowerCase()];
        final d = int.tryParse(mdy.group(2)!);
        final y = mdy.group(3) != null ? int.tryParse(mdy.group(3)!) : ref.year;
        if (d != null && m != null && y != null) {
          return DateTime(y, m, d, 23, 59, 59, 999);
        }
      }
    }
    return parseFlexibleDate(s);
  }

  /// Returns true when a reminder is incomplete, non-recurring, and strictly
  /// past its due time (date-only reminders become overdue only after that
  /// local calendar day ends).
  static bool isReminderOverdue(
    Map<String, dynamic> reminder, {
    DateTime? now,
  }) {
    final done =
        reminder['is_completed'] == true || reminder['is_completed'] == 1;
    if (done) return false;
    final recRaw = (reminder['recurrence'] ?? reminder['schedule_type'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    if (recRaw.isNotEmpty &&
        recRaw != 'once' &&
        recRaw != 'none' &&
        recRaw != 'one_time') {
      return false;
    }
    final dueRaw = (reminder['due_date'] ?? '').toString().trim();
    if (RegExp(
      r'\b(daily|every\s+day|every\s+\w+day|every\s+\d+|weekly|weekdays?|monthly|yearly)\b',
      caseSensitive: false,
    ).hasMatch(dueRaw)) {
      return false;
    }
    final ref = (now ?? DateTime.now()).toLocal();
    final due = parseReminderDue(dueRaw, now: ref);
    if (due == null) return false;
    return due.isBefore(ref);
  }

  /// Human-friendly reminder due label, prefixed with `"Overdue · "` when past due.
  static String formatReminderDue(
    Map<String, dynamic> reminder, {
    DateTime? now,
    bool? use24Hour,
  }) {
    final dueRaw = (reminder['due_date'] ?? 'Upcoming').toString().trim();
    final ref = (now ?? DateTime.now()).toLocal();
    final hasClockTime = RegExp(r'\d{1,2}:\d{2}').hasMatch(dueRaw);
    final baseLabel = hasClockTime
        ? formatFriendlyDateTime(dueRaw, now: ref, use24Hour: use24Hour)
        : (() {
            final parsed = parseReminderDue(dueRaw, now: ref);
            if (parsed == null) return formatEmbeddedTimes(dueRaw, use24Hour: use24Hour);
            final today = DateTime(ref.year, ref.month, ref.day);
            final target = DateTime(parsed.year, parsed.month, parsed.day);
            final diff = today.difference(target).inDays;
            if (diff == 0) return 'Today';
            if (diff == 1) return 'Yesterday';
            if (diff == -1) return 'Tomorrow';
            return parsed.year == ref.year
                ? DateFormat('MMM d').format(parsed)
                : DateFormat('MMM d, yyyy').format(parsed);
          })();
    if (isReminderOverdue(reminder, now: ref)) {
      return 'Overdue · $baseLabel';
    }
    return baseLabel;
  }

  /// Formats dates in friendly local style: "Today, 4:26 AM",
  /// "Yesterday, 8:15 PM", or "Dec 24, 9:00 AM".
  static String formatFriendlyDateTime(
    String raw, {
    DateTime? now,
    bool? use24Hour,
  }) {
    final clean = raw.trim();
    if (clean.isEmpty) return '';
    final low = clean.toLowerCase();
    if (low == 'today' || low == 'overdue' || low == 'priority' || low == 'all day') {
      return clean;
    }
    final dt = parseFlexibleDate(clean);
    if (dt == null) return formatEmbeddedTimes(clean, use24Hour: use24Hour);
    final ref = (now ?? DateTime.now()).toLocal();
    final today = DateTime(ref.year, ref.month, ref.day);
    final targetDay = DateTime(dt.year, dt.month, dt.day);
    final timeStr = formatDateTimeTime(dt, use24Hour: use24Hour);
    final diffDays = today.difference(targetDay).inDays;
    if (diffDays == 0) return 'Today, $timeStr';
    if (diffDays == 1) return 'Yesterday, $timeStr';
    if (diffDays == -1) return 'Tomorrow, $timeStr';
    if (dt.year == ref.year) {
      return '${DateFormat('MMM d').format(dt)}, $timeStr';
    }
    return '${DateFormat('MMM d, yyyy').format(dt)}, $timeStr';
  }

  static String formatDateTimeTime(DateTime dt, {bool? use24Hour}) {
    final use24 = use24Hour ?? defaultUse24Hour;
    return DateFormat(use24 ? 'HH:mm' : 'h:mm a').format(dt.toLocal());
  }

  /// Converts a time like `"08:30"` or `"8:30 AM"` into spoken English words:
  /// `"eight thirty a.m."`.
  static String spokenTimeWords(int hh, int mm, {bool? explicitPm, bool? explicitAm}) {
    final isPm = explicitPm == true
        ? true
        : (explicitAm == true ? false : hh >= 12);
    final hasPeriod = explicitPm == true || explicitAm == true;
    if (!hasPeriod && hh == 0 && mm == 0) return 'midnight';
    if (!hasPeriod && hh == 12 && mm == 0) return 'noon';
    var h12 = hh % 12;
    if (h12 == 0) h12 = 12;
    final hWord = numberWord(h12);
    final period = isPm ? 'p.m.' : 'a.m.';
    if (mm == 0) return '$hWord $period';
    final mWord = mm < 10 ? 'oh ${numberWord(mm)}' : numberWord(mm);
    return '$hWord $mWord $period';
  }

  static String numberWord(int n) {
    const words = [
      'zero',
      'one',
      'two',
      'three',
      'four',
      'five',
      'six',
      'seven',
      'eight',
      'nine',
      'ten',
      'eleven',
      'twelve',
      'thirteen',
      'fourteen',
      'fifteen',
      'sixteen',
      'seventeen',
      'eighteen',
      'nineteen',
      'twenty',
      'twenty-one',
      'twenty-two',
      'twenty-three',
      'twenty-four',
      'twenty-five',
      'twenty-six',
      'twenty-seven',
      'twenty-eight',
      'twenty-nine',
      'thirty',
      'thirty-one',
      'thirty-two',
      'thirty-three',
      'thirty-four',
      'thirty-five',
      'thirty-six',
      'thirty-seven',
      'thirty-eight',
      'thirty-nine',
      'forty',
      'forty-one',
      'forty-two',
      'forty-three',
      'forty-four',
      'forty-five',
      'forty-six',
      'forty-seven',
      'forty-eight',
      'forty-nine',
      'fifty',
      'fifty-one',
      'fifty-two',
      'fifty-three',
      'fifty-four',
      'fifty-five',
      'fifty-six',
      'fifty-seven',
      'fifty-eight',
      'fifty-nine',
    ];
    return (n >= 0 && n < words.length) ? words[n] : n.toString();
  }
}
