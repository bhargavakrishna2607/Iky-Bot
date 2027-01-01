class TodoItem {
  final String id;
  final String title;
  final String? notes;
  final String? dueDate; // Local YYYY-MM-DD, optional
  final String? dueTime; // 24h HH:MM, optional
  final bool done;
  final DateTime createdAt;
  final DateTime? completedAt;
  final bool reminderEnabled;
  final String? reminderTime; // 24h HH:MM, optional
  final bool addToCalendar;
  final String? calendarId;
  final String? calendarEventId;
  final bool isHighPriority;

  const TodoItem({
    required this.id,
    required this.title,
    this.notes,
    this.dueDate,
    this.dueTime,
    this.done = false,
    required this.createdAt,
    this.completedAt,
    this.reminderEnabled = false,
    this.reminderTime,
    this.addToCalendar = false,
    this.calendarId,
    this.calendarEventId,
    this.isHighPriority = false,
  });

  DateTime? get dueDateParsed {
    if (dueDate == null || dueDate!.trim().isEmpty) return null;
    final p = DateTime.tryParse(dueDate!.trim());
    if (p == null) return null;
    return DateTime(p.year, p.month, p.day);
  }

  DateTime? get dueDateTimeLocal {
    final d = dueDateParsed;
    if (d == null) return null;
    if (dueTime == null || dueTime!.trim().isEmpty) {
      return d;
    }
    final parts = dueTime!.trim().split(':');
    final hh = int.tryParse(parts[0]) ?? 9;
    final mm = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    return DateTime(d.year, d.month, d.day, hh, mm);
  }

  bool get hasDueDate => dueDateParsed != null;

  bool isDueOn(DateTime day) {
    final d = dueDateParsed;
    if (d == null) return false;
    return d.year == day.year && d.month == day.month && d.day == day.day;
  }

  bool isOverdue([DateTime? now]) {
    if (done) return false;
    final d = dueDateParsed;
    if (d == null) return false;
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    return d.isBefore(today);
  }

  bool isDueTodayOrOverdue([DateTime? now]) {
    final d = dueDateParsed;
    if (d == null) return false;
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    return !d.isAfter(today);
  }

  bool isDueUpcoming([DateTime? now]) {
    final d = dueDateParsed;
    if (d == null) return false;
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    return d.isAfter(today);
  }

  String bucket([DateTime? now]) {
    if (done) return 'done';
    if (!hasDueDate) return 'no_date';
    if (isDueTodayOrOverdue(now)) return 'today';
    return 'upcoming';
  }

  TodoItem copyWith({
    String? id,
    String? title,
    String? notes,
    bool clearNotes = false,
    String? dueDate,
    bool clearDueDate = false,
    String? dueTime,
    bool clearDueTime = false,
    bool? done,
    DateTime? createdAt,
    DateTime? completedAt,
    bool clearCompletedAt = false,
    bool? reminderEnabled,
    String? reminderTime,
    bool clearReminderTime = false,
    bool? addToCalendar,
    String? calendarId,
    String? calendarEventId,
    bool clearCalendarLink = false,
    bool? isHighPriority,
  }) {
    return TodoItem(
      id: id ?? this.id,
      title: title ?? this.title,
      notes: clearNotes ? null : (notes ?? this.notes),
      dueDate: clearDueDate ? null : (dueDate ?? this.dueDate),
      dueTime: clearDueTime ? null : (dueTime ?? this.dueTime),
      done: done ?? this.done,
      createdAt: createdAt ?? this.createdAt,
      completedAt: clearCompletedAt ? null : (completedAt ?? this.completedAt),
      reminderEnabled: reminderEnabled ?? this.reminderEnabled,
      reminderTime: clearReminderTime ? null : (reminderTime ?? this.reminderTime),
      addToCalendar: addToCalendar ?? this.addToCalendar,
      calendarId: clearCalendarLink ? null : (calendarId ?? this.calendarId),
      calendarEventId:
          clearCalendarLink ? null : (calendarEventId ?? this.calendarEventId),
      isHighPriority: isHighPriority ?? this.isHighPriority,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'title': title,
      'notes': notes,
      'due_date': dueDate,
      'due_time': dueTime,
      'done': done ? 1 : 0,
      'created_at': createdAt.toIso8601String(),
      'completed_at': completedAt?.toIso8601String(),
      'reminder_enabled': reminderEnabled ? 1 : 0,
      'reminder_time': reminderTime,
      'add_to_calendar': addToCalendar ? 1 : 0,
      'calendar_id': calendarId,
      'calendar_event_id': calendarEventId,
      'is_high_priority': isHighPriority ? 1 : 0,
    };
  }

  factory TodoItem.fromMap(Map<String, dynamic> m) {
    final doneRaw = m['done'];
    final remRaw = m['reminder_enabled'];
    final calRaw = m['add_to_calendar'];
    final prioRaw = m['is_high_priority'];
    return TodoItem(
      id: (m['id'] ?? '').toString(),
      title: (m['title'] ?? '').toString(),
      notes: (m['notes']?.toString().trim().isNotEmpty ?? false)
          ? m['notes'].toString()
          : null,
      dueDate: (m['due_date']?.toString().trim().isNotEmpty ?? false)
          ? m['due_date'].toString().trim()
          : null,
      dueTime: (m['due_time']?.toString().trim().isNotEmpty ?? false)
          ? m['due_time'].toString().trim()
          : null,
      done: doneRaw == true || doneRaw == 1,
      createdAt: DateTime.tryParse((m['created_at'] ?? '').toString()) ??
          DateTime.now(),
      completedAt: m['completed_at'] != null
          ? DateTime.tryParse(m['completed_at'].toString())
          : null,
      reminderEnabled: remRaw == true || remRaw == 1,
      reminderTime: (m['reminder_time']?.toString().trim().isNotEmpty ?? false)
          ? m['reminder_time'].toString().trim()
          : null,
      addToCalendar: calRaw == true || calRaw == 1,
      calendarId: (m['calendar_id']?.toString().trim().isNotEmpty ?? false)
          ? m['calendar_id'].toString().trim()
          : null,
      calendarEventId:
          (m['calendar_event_id']?.toString().trim().isNotEmpty ?? false)
              ? m['calendar_event_id'].toString().trim()
              : null,
      isHighPriority: prioRaw == true || prioRaw == 1,
    );
  }
}
