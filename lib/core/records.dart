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
    this.url = '',
    this.imageMd5,
    this.imageVaultEncB64,
    this.folderId,
    this.sortIndex = 0,
  });

  final String guid;
  final int updatedAt;

  final String title; // 名称：网站名或 APP 名
  final String username;
  final String password;
  final String phone;
  final String email;
  final List<String> tags;
  final String remark;

  /// 网址（登录页地址）。与 [title] 分开存：
  ///
  /// 老版本把网址和 APP 名混在 [title] 里，导致「打开链接」对纯 APP 名无反应、
  /// 对「GitHub」这种名称又看不出该去哪。新版本拆成两个字段，[title] 只放显示
  /// 名称（可为自动识别的网站名），[url] 只放可打开的地址。
  ///
  /// 旧记录没有这个键，读出为空串；此时 [linkText] 会回退到 [title]，
  /// 保证升级后老数据仍能复制/打开链接。
  final String url;

  final bool isPinned;
  final int useCount;
  final int? lastUsedAt;

  /// 云端 `.img` 对象字节 MD5（小写 hex）；无图时为 null。
  final String? imageMd5;

  /// 仅本地：保险库加密后的图片 Base64。
  final String? imageVaultEncB64;

  /// 所属文件夹 id；null 表示「未分类」。
  ///
  /// 旧版本创建的记录没有这个键，读出即 null——因此升级后老数据全部落在
  /// 「未分类」里，行为与升级前一致（见 [fromJson]）。
  final String? folderId;

  /// 文件夹内的手动排序位。0 表示「从未手动排过」，此时沿用旧版的自动排序
  /// （置顶 → 常用 → 最近使用 → 最近修改），保证老用户升级后看到的顺序不变。
  final int sortIndex;

  /// 供「复制链接 / 打开链接」使用的原文：优先新字段 [url]；
  /// 老数据（url 为空）回退到 [title]——当年网址就存在 title 里。
  String get linkText => url.trim().isNotEmpty ? url.trim() : title.trim();

  AccountRecord copyWith({
    int? updatedAt,
    String? title,
    String? url,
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
    Object? folderId = _kUnsetImageField,
    int? sortIndex,
  }) {
    return AccountRecord(
      guid: guid,
      updatedAt: updatedAt ?? this.updatedAt,
      title: title ?? this.title,
      url: url ?? this.url,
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
      folderId: identical(folderId, _kUnsetImageField) ? this.folderId : folderId as String?,
      sortIndex: sortIndex ?? this.sortIndex,
    );
  }

  /// 只在真的有值时才写入新字段——旧记录重新保存后不会凭空多出
  /// `folderId: null` / `sortIndex: 0`，减少与其它设备的内容差异。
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
        if (url.isNotEmpty) 'url': url,
        if (imageMd5 != null) 'imageMd5': imageMd5,
        if (imageVaultEncB64 != null) 'imageVaultEncB64': imageVaultEncB64,
        if (folderId != null) 'folderId': folderId,
        if (sortIndex != 0) 'sortIndex': sortIndex,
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
      // 旧版本没有 url：读出为空，linkText 会自动回退到 title。
      url: (json['url'] ?? '').toString(),
      imageMd5: json['imageMd5']?.toString(),
      imageVaultEncB64: json['imageVaultEncB64']?.toString(),
      // 旧版本没有这两个键：folderId 落空（未分类），sortIndex 为 0（沿用自动排序）。
      folderId: (json['folderId']?.toString().isEmpty ?? true) ? null : json['folderId']!.toString(),
      sortIndex: (json['sortIndex'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 账号文件夹。单层结构：不支持嵌套，避免拖拽与同步复杂化。
class AccountFolder {
  const AccountFolder({
    required this.id,
    required this.name,
    required this.sortIndex,
    this.color,
  });

  final String id;
  final String name;
  final int sortIndex;

  /// 文件夹强调色（ARGB 整数）。null = 使用主题默认色。
  ///
  /// 只在设置过时才写入 JSON，旧数据读进来就是 null，不会因为新增字段而失配。
  final int? color;

  AccountFolder copyWith({
    String? name,
    int? sortIndex,
    int? color,
    bool clearColor = false,
  }) =>
      AccountFolder(
        id: id,
        name: name ?? this.name,
        sortIndex: sortIndex ?? this.sortIndex,
        color: clearColor ? null : (color ?? this.color),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'sortIndex': sortIndex,
        if (color != null) 'color': color,
      };

  static AccountFolder fromJson(Map<String, Object?> j) => AccountFolder(
        id: j['id']!.toString(),
        name: (j['name'] ?? '').toString(),
        sortIndex: (j['sortIndex'] as num?)?.toInt() ?? 0,
        color: (j['color'] as num?)?.toInt(),
      );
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
    this.folderId,
    this.sortIndex = 0,
  });

  final String guid;
  final int updatedAt;

  final String title;
  final String content;
  final List<String> tags;

  final bool isPinned;

  final String? imageMd5;
  final String? imageVaultEncB64;

  /// 所属笔记文件夹；null = 未分类。老数据没有这个字段，读进来就是 null。
  final String? folderId;

  /// 组内手动排序位；0 表示从未手动排过，沿用旧的自动排序。
  final int sortIndex;

  PrivateNote copyWith({
    int? updatedAt,
    String? title,
    String? content,
    List<String>? tags,
    bool? isPinned,
    Object? imageMd5 = _kUnsetImageField,
    Object? imageVaultEncB64 = _kUnsetImageField,
    Object? folderId = _kUnsetImageField,
    int? sortIndex,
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
      folderId: identical(folderId, _kUnsetImageField) ? this.folderId : folderId as String?,
      sortIndex: sortIndex ?? this.sortIndex,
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
        // 只在设置过时才写，保证老数据重新保存后不会凭空多出字段
        if (folderId != null) 'folderId': folderId,
        if (sortIndex != 0) 'sortIndex': sortIndex,
      };

  static PrivateNote fromJson(Map<String, Object?> json) {
    final tags = (json['tags'] as List?)?.map((e) => e.toString()).toList() ?? const <String>[];
    final rawFolder = json['folderId']?.toString();
    return PrivateNote(
      guid: json['guid']!.toString(),
      updatedAt: (json['updatedAt'] as num).toInt(),
      title: (json['title'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      tags: tags,
      isPinned: json['isPinned'] == true,
      imageMd5: json['imageMd5']?.toString(),
      imageVaultEncB64: json['imageVaultEncB64']?.toString(),
      folderId: (rawFolder == null || rawFolder.isEmpty) ? null : rawFolder,
      sortIndex: (json['sortIndex'] as num?)?.toInt() ?? 0,
    );
  }
}
