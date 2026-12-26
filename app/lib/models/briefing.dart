class BriefingItem {
  final String title;
  final String time;
  final String category; // "calendar", "email", "reminder", "todo"
  final String priority; // "urgent", "next", "today", "inbox"

  BriefingItem({
    required this.title,
    required this.time,
    required this.category,
    this.priority = 'today',
  });

  factory BriefingItem.fromJson(Map<String, dynamic> json) {
    return BriefingItem(
      title: json['title'] ?? '',
      time: json['time'] ?? '',
      category: json['category'] ?? 'calendar',
      priority: json['priority'] ?? 'today',
    );
  }
}

class MorningBriefing {
  final String greeting;
  final String dateText;
  final int unreadEmailsCount;
  final int scheduleItemsCount;
  final int remindersCount;
  final String speechText;
  final List<BriefingItem> items;

  MorningBriefing({
    required this.greeting,
    required this.dateText,
    required this.unreadEmailsCount,
    required this.scheduleItemsCount,
    required this.remindersCount,
    required this.speechText,
    required this.items,
  });

  factory MorningBriefing.fromJson(Map<String, dynamic> json) {
    return MorningBriefing(
      greeting: json['greeting'] ?? 'Good morning!',
      dateText: json['date_text'] ?? 'Today',
      unreadEmailsCount: json['unread_emails_count'] ?? 0,
      scheduleItemsCount: json['schedule_items_count'] ?? 0,
      remindersCount: json['reminders_count'] ?? 0,
      speechText: json['speech_text'] ?? '',
      items: (json['items'] as List<dynamic>? ?? [])
          .map((item) => BriefingItem.fromJson(item))
          .toList(),
    );
  }
}
