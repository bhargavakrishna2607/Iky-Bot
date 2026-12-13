class ConversationSummary {
  final String id;
  final String title;
  final String? lastMessage;
  final String? lastUserMessage;
  final String? lastAssistantMessage;
  final int messageCount;
  final DateTime createdAt;
  final DateTime updatedAt;

  ConversationSummary({
    required this.id,
    required this.title,
    this.lastMessage,
    this.lastUserMessage,
    this.lastAssistantMessage,
    this.messageCount = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  factory ConversationSummary.fromJson(Map<String, dynamic> json) {
    return ConversationSummary(
      id: json['id'] ?? '',
      title: json['title'] ?? 'New Chat',
      lastMessage: json['last_message'],
      lastUserMessage: json['last_user_message'],
      lastAssistantMessage: json['last_assistant_message'],
      messageCount: json['message_count'] ?? 0,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at']) ?? DateTime.now()
          : DateTime.now(),
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at']) ?? DateTime.now()
          : DateTime.now(),
    );
  }
}
