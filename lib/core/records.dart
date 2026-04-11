enum RecordType {
  account,
  note,
}

RecordType recordTypeFromString(String s) => s == 'note' ? RecordType.note : RecordType.account;
String recordTypeToString(RecordType t) => t == RecordType.note ? 'note' : 'account';

/// [copyWith] 中区分「未传入」与「显式设为 null」（否则无法清除可选配图字段）。
class _CopyWithUnset {
  const _CopyWithUnset();
}

const _kUnsetImageField = _CopyWithUnset();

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
    this.imageMd5,
    this.imageVaultEncB64,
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

  /// 云端 `.img` 对象字节 MD5（小写 hex）；无图时为 null。
  final String? imageMd5;

  /// 仅本地：保险库加密后的图片 Base64。
  final String? imageVaultEncB64;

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
    Object? imageMd5 = _kUnsetImageField,
    Object? imageVaultEncB64 = _kUnsetImageField,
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
      imageMd5: identical(imageMd5, _kUnsetImageField) ? this.imageMd5 : imageMd5 as String?,
      imageVaultEncB64: identical(imageVaultEncB64, _kUnsetImageField)
          ? this.imageVaultEncB64
          : imageVaultEncB64 as String?,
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
        if (imageMd5 != null) 'imageMd5': imageMd5,
        if (imageVaultEncB64 != null) 'imageVaultEncB64': imageVaultEncB64,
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
      imageMd5: json['imageMd5']?.toString(),
      imageVaultEncB64: json['imageVaultEncB64']?.toString(),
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
    this.imageMd5,
    this.imageVaultEncB64,
  });

  final String guid;
  final int updatedAt;

  final String title;
  final String content;
  final List<String> tags;

  final bool isPinned;

  final String? imageMd5;
  final String? imageVaultEncB64;

  PrivateNote copyWith({
    int? updatedAt,
    String? title,
    String? content,
    List<String>? tags,
    bool? isPinned,
    Object? imageMd5 = _kUnsetImageField,
    Object? imageVaultEncB64 = _kUnsetImageField,
  }) {
    return PrivateNote(
      guid: guid,
      updatedAt: updatedAt ?? this.updatedAt,
      title: title ?? this.title,
      content: content ?? this.content,
      tags: tags ?? this.tags,
      isPinned: isPinned ?? this.isPinned,
      imageMd5: identical(imageMd5, _kUnsetImageField) ? this.imageMd5 : imageMd5 as String?,
      imageVaultEncB64: identical(imageVaultEncB64, _kUnsetImageField)
          ? this.imageVaultEncB64
          : imageVaultEncB64 as String?,
    );
  }

  Map<String, Object?> toJson() => {
        'type': 'note',
        'guid': guid,
        'updatedAt': updatedAt,
        'title': title,
        'content': content,
        'tags': tags,
        'isPinned': isPinned,
        if (imageMd5 != null) 'imageMd5': imageMd5,
        if (imageVaultEncB64 != null) 'imageVaultEncB64': imageVaultEncB64,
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
      imageMd5: json['imageMd5']?.toString(),
      imageVaultEncB64: json['imageVaultEncB64']?.toString(),
    );
  }
}
