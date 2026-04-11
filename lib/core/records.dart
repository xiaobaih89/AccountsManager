enum RecordType {
  account,
  note,
}

RecordType recordTypeFromString(String s) => s == 'note' ? RecordType.note : RecordType.account;
String recordTypeToString(RecordType t) => t == RecordType.note ? 'note' : 'account';

class AccountRecord {
  AccountRecord({
    required this.guid,
    required this.updatedAt,
    required this.title,
    required this.username,
    required this.password,
    required this.phone,
    required this.email,
    required this.tags,
    required this.remark,
    required this.isPinned,
    required this.useCount,
    required this.lastUsedAt,
  });

  final String guid;
  final int updatedAt;

  final String title; // 网址/APP名
  final String username;
  final String password;
  final String phone;
  final String email;
  final List<String> tags;
  final String remark;

  final bool isPinned;
  final int useCount;
  final int? lastUsedAt;

  AccountRecord copyWith({
    int? updatedAt,
    String? title,
    String? username,
    String? password,
    String? phone,
    String? email,
    List<String>? tags,
    String? remark,
    bool? isPinned,
    int? useCount,
    int? lastUsedAt,
  }) {
    return AccountRecord(
      guid: guid,
      updatedAt: updatedAt ?? this.updatedAt,
      title: title ?? this.title,
      username: username ?? this.username,
      password: password ?? this.password,
      phone: phone ?? this.phone,
      email: email ?? this.email,
      tags: tags ?? this.tags,
      remark: remark ?? this.remark,
      isPinned: isPinned ?? this.isPinned,
      useCount: useCount ?? this.useCount,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
    );
  }

  Map<String, Object?> toJson() => {
        'type': 'account',
        'guid': guid,
        'updatedAt': updatedAt,
        'title': title,
        'username': username,
        'password': password,
        'phone': phone,
        'email': email,
        'tags': tags,
        'remark': remark,
        'isPinned': isPinned,
        'useCount': useCount,
        'lastUsedAt': lastUsedAt,
      };

  static AccountRecord fromJson(Map<String, Object?> json) {
    final tags = (json['tags'] as List?)?.map((e) => e.toString()).toList() ?? const <String>[];
    return AccountRecord(
      guid: json['guid']!.toString(),
      updatedAt: (json['updatedAt'] as num).toInt(),
      title: (json['title'] ?? '').toString(),
      username: (json['username'] ?? '').toString(),
      password: (json['password'] ?? '').toString(),
      phone: (json['phone'] ?? '').toString(),
      email: (json['email'] ?? '').toString(),
      tags: tags,
      remark: (json['remark'] ?? '').toString(),
      isPinned: json['isPinned'] == true,
      useCount: (json['useCount'] as num?)?.toInt() ?? 0,
      lastUsedAt: (json['lastUsedAt'] as num?)?.toInt(),
    );
  }
}

class PrivateNote {
  PrivateNote({
    required this.guid,
    required this.updatedAt,
    required this.title,
    required this.content,
    required this.tags,
    required this.isPinned,
  });

  final String guid;
  final int updatedAt;

  final String title;
  final String content;
  final List<String> tags;

  final bool isPinned;

  Map<String, Object?> toJson() => {
        'type': 'note',
        'guid': guid,
        'updatedAt': updatedAt,
        'title': title,
        'content': content,
        'tags': tags,
        'isPinned': isPinned,
      };

  static PrivateNote fromJson(Map<String, Object?> json) {
    final tags = (json['tags'] as List?)?.map((e) => e.toString()).toList() ?? const <String>[];
    return PrivateNote(
      guid: json['guid']!.toString(),
      updatedAt: (json['updatedAt'] as num).toInt(),
      title: (json['title'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      tags: tags,
      isPinned: json['isPinned'] == true,
    );
  }
}

