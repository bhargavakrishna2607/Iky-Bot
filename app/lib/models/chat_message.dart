class ActionConfirmation {
  final String actionId;
  final String actionType; // e.g. "send_email", "send_telegram", "delete_task", "delete_reminder"
  final String title;
  final String summary;
  final Map<String, dynamic> payload;
  bool isConfirmed;
  bool isCancelled;

  ActionConfirmation({
    required this.actionId,
    required this.actionType,
    required this.title,
    required this.summary,
    required this.payload,
    this.isConfirmed = false,
    this.isCancelled = false,
  });

  factory ActionConfirmation.fromJson(Map<String, dynamic> json) {
    return ActionConfirmation(
      actionId: json['action_id'] ?? '',
      actionType: json['action_type'] ?? '',
      title: json['title'] ?? 'Action Confirmation Required',
      summary: json['summary'] ?? '',
      payload: Map<String, dynamic>.from(json['payload'] ?? {}),
      isConfirmed: json['is_confirmed'] ?? false,
      isCancelled: json['is_cancelled'] ?? false,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'action_id': actionId,
      'action_type': actionType,
      'title': title,
      'summary': summary,
      'payload': payload,
      'is_confirmed': isConfirmed,
      'is_cancelled': isCancelled,
    };
  }
}

class ChatMessage {
  final String id;
  final String text;
  final bool isUser;
  final DateTime timestamp;
  final bool isVoice;
  final String? voiceUrl;
  final ActionConfirmation? confirmation;
  final List<String>? toolCalls;
  final bool isStreaming;
  final bool isIncomplete;
  final String? incompleteReason;
  final String? actionType;
  final String? actionLabel;
  final String? secondaryActionType;
  final String? secondaryActionLabel;
  final Map<String, dynamic>? actionPayload;

  ChatMessage({
    required this.id,
    required this.text,
    required this.isUser,
    required this.timestamp,
    this.isVoice = false,
    this.voiceUrl,
    this.confirmation,
    this.toolCalls,
    this.isStreaming = false,
    this.isIncomplete = false,
    this.incompleteReason,
    this.actionType,
    this.actionLabel,
    this.secondaryActionType,
    this.secondaryActionLabel,
    this.actionPayload,
  });

  ChatMessage copyWith({
    String? id,
    String? text,
    bool? isUser,
    DateTime? timestamp,
    bool? isVoice,
    String? voiceUrl,
    ActionConfirmation? confirmation,
    List<String>? toolCalls,
    bool? isStreaming,
    bool? isIncomplete,
    String? incompleteReason,
    String? actionType,
    String? actionLabel,
    String? secondaryActionType,
    String? secondaryActionLabel,
    Map<String, dynamic>? actionPayload,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      text: text ?? this.text,
      isUser: isUser ?? this.isUser,
      timestamp: timestamp ?? this.timestamp,
      isVoice: isVoice ?? this.isVoice,
      voiceUrl: voiceUrl ?? this.voiceUrl,
      confirmation: confirmation ?? this.confirmation,
      toolCalls: toolCalls ?? this.toolCalls,
      isStreaming: isStreaming ?? this.isStreaming,
      isIncomplete: isIncomplete ?? this.isIncomplete,
      incompleteReason: incompleteReason ?? this.incompleteReason,
      actionType: actionType ?? this.actionType,
      actionLabel: actionLabel ?? this.actionLabel,
      secondaryActionType: secondaryActionType ?? this.secondaryActionType,
      secondaryActionLabel: secondaryActionLabel ?? this.secondaryActionLabel,
      actionPayload: actionPayload ?? this.actionPayload,
    );
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    return ChatMessage(
      id: json['id'] ?? '',
      text: json['text'] ?? '',
      isUser: json['is_user'] ?? false,
      timestamp: json['timestamp'] != null
          ? DateTime.parse(json['timestamp'])
          : DateTime.now(),
      isVoice: json['is_voice'] ?? false,
      voiceUrl: json['voice_url'],
      confirmation: json['confirmation'] != null
          ? ActionConfirmation.fromJson(json['confirmation'])
          : null,
      toolCalls: json['tool_calls'] != null
          ? List<String>.from(json['tool_calls'])
          : null,
      isStreaming: json['is_streaming'] ?? false,
      isIncomplete: json['is_incomplete'] ?? false,
      incompleteReason: json['incomplete_reason']?.toString(),
      actionType: json['action_type']?.toString(),
      actionLabel: json['action_label']?.toString(),
      secondaryActionType: json['secondary_action_type']?.toString(),
      secondaryActionLabel: json['secondary_action_label']?.toString(),
      actionPayload: json['action_payload'] is Map
          ? Map<String, dynamic>.from(json['action_payload'] as Map)
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'text': text,
      'is_user': isUser,
      'timestamp': timestamp.toIso8601String(),
      'is_voice': isVoice,
      'voice_url': voiceUrl,
      'confirmation': confirmation?.toJson(),
      'tool_calls': toolCalls,
      'is_streaming': isStreaming,
      if (isIncomplete) 'is_incomplete': isIncomplete,
      if (incompleteReason != null) 'incomplete_reason': incompleteReason,
      if (actionType != null) 'action_type': actionType,
      if (actionLabel != null) 'action_label': actionLabel,
      if (secondaryActionType != null)
        'secondary_action_type': secondaryActionType,
      if (secondaryActionLabel != null)
        'secondary_action_label': secondaryActionLabel,
      if (actionPayload != null) 'action_payload': actionPayload,
    };
  }
}
