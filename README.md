# 账号管理器（Accounts Manager）

面向 **Windows 10+** 与 **Android** 的离线优先账号与私密笔记管理：主密码经 PBKDF2 派生密钥，数据以 AES-256-GCM 存入本地 SQLite，解锁后仅在内存中持有明文；支持检索、置顶、常用排序、剪贴板一键复制与超时清空、随机密码生成、**S3 兼容存储云同步**、**可迁移库**导出/导入，以及账号/笔记各 **至多一张配图**（本地加密 + 云端分文件同步）。

> 本仓库是 [bamboo98/AccountsManager](https://github.com/bamboo98/AccountsManager) 的 fork，
> 对密钥派生、主密码策略与若干数据安全问题做了重做，**不兼容上游创建的数据**，
> 详见下方「安全模型」。

## 功能概览

| 能力 | 说明 |
|------|------|
| 本地加密 / 多保险库 | 主密码 → `PBKDF2` → 派生 `uid` 与两把工作密钥；每个主密码对应独立 SQLite（`accounts_<uid>.db`）与独立配置键；**解锁不会新建库**，新建必须显式操作 |
| 主密码策略 | ≥10 位，必须含小写、大写、数字、特殊字符；内嵌 5000 条常见弱口令黑名单（含 leet 变形） |
| 云路径 | 每位用户默认 S3 前缀 `accounts_manager/<uid>`，与不同主密码隔离 |
| 账号与私密笔记 | CRUD、搜索、置顶、按常用/时间排序、相对时间展示；列表不加载配图，进入详情/编辑再加载；账号分「名称」与「网址」两个字段，粘贴网址自动识别网站名（`github.com` → GitHub），可一键复制链接、在默认浏览器打开 |
| 配图（账号 / 笔记） | 每条最多 **1** 张图（JPEG/PNG/GIF）；**本地**用保险库密钥加密后存于记录；**云端**大图单独对象 `records/<guid>.img`（wire 加密）；详情内缩略图限宽解码；全屏查看支持 Android 长按存到「下载」、Windows 用系统查看器打开（临时文件用完即删） |
| 剪贴板与密码 | 复制用户名/密码/条目；可配置自动清空秒数；**锁定时自动清空本应用写入的剪贴板内容** |
| 自动锁定 | 闲置 1/5/15/30 分钟（可关）+ 切到后台立即锁定（可关） |
| 可迁移库 | 用 wire 密钥加密导出，跨设备需**同一主密码**；导入按 GUID 合并，冲突可跳过/覆盖/保留两份；导入前尝试备份 `.preimport` 快照 |
| 云同步 | S3 兼容端点、SigV4、清单 + 逐条对象；清单带 **HMAC 完整性校验**；租约用**条件写**原子抢占；仅接受 `https://`；冲突策略与导入一致，支持冲突弹窗处理 |
| 配置迁移 | 「导出配置链接」把 Endpoint/Bucket/AK/SK 用主密码加密成一条 `amcfg://v1.…` 链接（或存成 `.txt`），另一台设备粘贴/选文件即可导入，免去手抄长密钥 |
| 安全与隐私 | Windows / Android 防截图（能力范围内，可选） |

## 安全模型

### 密钥派生

```
master   = PBKDF2-HMAC-SHA256(主密码, "accounts-manager/kdf/v1", 310000, 32)
uid      = hex(HMAC-SHA256(master, "accounts-manager/uid/v1")[:8])    // 16 位 hex
k_vault  = HMAC-SHA256(master, "accounts-manager/vault/v1")           // 本地库
k_wire   = HMAC-SHA256(master, "accounts-manager/wire/v1")            // 云端 / 可迁移库
```

设计要点：

1. **只跑一次 PBKDF2**。`uid` 与密钥同价派生，因此「用 uid 猜密码」不比「直接解密」
   便宜，不存在廉价校验器。
   （上游用 `SHA256(固定盐+密码)[:16]` 算 uid，且该 uid 出现在库文件名与 S3 路径里，
   等于公开一个比 KDF 快约 5 万倍的密码检查器。）
2. **密钥分离**。本地库与云端使用不同的工作密钥，任一侧泄露不会直接暴露另一侧。
3. **不使用每库随机盐**。PBKDF2 的 salt 参数填固定域分隔常量。安全性由
   **主密码的熵**保证，不依赖盐的随机性——这也是主密码要求 10 位 + 黑名单的原因。
4. **迭代次数 310000**。纯 Dart 实现实测：桌面 AOT 约 1.0 s、手机约 2–3 s。
   OWASP 建议的 600000 在此实现下会让手机解锁接近 6 s，故折中。
   迭代次数只是第二道防线，真正的防线是主密码熵与黑名单。

`uid` 由主密码决定，因此同一主密码在任意设备上得到同一个库路径与云端前缀，
可跨设备恢复；代价是**不同主密码就是不同保险库**，没有「账户」概念。

### 加密

- AES-256-GCM，每条记录独立随机 12 字节 nonce；
- 记录 AAD = `"<guid>|<type>|<updatedAt>"`，可防记录互换与时间戳篡改；
- 密文格式 `cipherText || mac(16B)`，nonce 单独存储；
- 解锁后才在内存中持有明文，锁定时清空。

### 云端泄露面

上传到 S3 的对象：

| 对象 | 内容 |
|---|---|
| `<前缀>/manifest.v1.json` | 明文 JSON：记录数、每条 guid/type/updatedAt/deleted + 密文，附 `mac` |
| `<前缀>/records/<guid>.bin` | 单条记录密文 |
| `<前缀>/records/<guid>.img` | 配图密文 |

**记录内容（标题、用户名、密码、笔记正文）是密文，看不到。** 但「有几条记录、
什么时候改的、哪些被删了」这类元数据是可见的——这是为了增量同步做的取舍。

`mac` 用 `k_wire` 对 items 做 HMAC，可发现清单被篡改或回滚；没有它，桶的运维方
可以静默删除条目或把整库回滚到旧版本而客户端察觉不到。

### 配置迁移链接

「导出配置链接」生成的 `amcfg://v1.<密文>` 包含 Endpoint / Bucket / AK / SK / 文件夹。

- 加密用 `k_config = HMAC(master, "accounts-manager/config/v1")`，与 `k_vault`、`k_wire`
  做域分离；AAD 固定为 `accounts-manager/s3config/v1`，密文布局 `nonce(12) || ct || mac(16)`。
- **为什么藏在链接里而不是传到某个服务器**：新设备还没有任何 S3 凭据，把配置放进同一个桶
  就永远取不回来。链接自包含，不依赖托管、离线可用。
- 拿到链接 ≠ 拿到凭据：还需要主密码才能解开。但主密码弱 + 链接泄露 = 凭据泄露，
  所以 UI 里明确提示「别发到公开群组，发完删掉」。
- 密文被改动或截断会被 GCM 直接拒绝，不会出现「导入了一半」的状态。

### 已知残余风险

- **记住主密码就记住了一切**：没有找回入口、没有后门，忘记即无法恢复。
- 固定盐 + 弱主密码 = 全应用共享的预计算表可以一次命中。黑名单只能挡住已知弱口令，
  挡不住「看起来合规但可预测」的自创密码。
- 部分 S3 兼容网关不支持条件写（`If-None-Match`），此时租约退化为非原子，可能并发写。
- 云端元数据（条数/类型/时间）未加密。
- 临时目录里解密后的配图在「打开到删除」的窗口内以明文存在（Windows 为 2 分钟）。
- 未做二进制与源码一致性校验：想确认发布的 exe/apk 没有额外改动，请自行从源码构建。

## 技术栈

Flutter 3.x、Dart 3.5+、`cryptography`（AES-GCM）、`crypto`（SHA-256/HMAC）、`sqlite3` +
`sqlite3_flutter_libs`、`aws_signature_v4`（S3 请求签名）、`image_picker`（选图）、
`media_store_plus`（Android 公共下载目录保存）。

## 仓库与运行

克隆后：

```bash
flutter pub get
flutter run -d windows
# 或连接设备后
flutter run -d <device-id>
```

### 测试

```bash
flutter analyze
flutter test
```

### 构建 Android 的环境要求

Flutter 3.50 的 Android 工具链要求较新，缺任何一个都会在构建中期才报错，先备齐：

| 组件 | 版本 | 说明 |
|---|---|---|
| JDK | **21 或更高** | AGP 9.3 的 lint 用到 `List.removeLast()`（Java 21 API），用 JDK 17 会崩 |
| Gradle | 9.5.0 | 见 `android/gradle/wrapper/gradle-wrapper.properties` |
| AGP | 9.3.1 | 见 `android/settings.gradle.kts` |
| Kotlin | 2.4.20 | 同上 |
| Android SDK | platform 34/35/36 + build-tools 34/35/36 + NDK 28.2.13676358 + CMake 3.22.1 | `jni` 插件走 CMake 原生构建，需要 NDK |

几处已知的坑（已在 `android/` 下的构建脚本里处理，改动前请先读注释）：

- `kotlin.incremental=false`：pub 缓存在 C 盘、工程在 D 盘时，Kotlin 增量编译会抛
  `this and base files have different roots`。
- `screen_protector 1.5.3` 在 AGP ≥ 9 时不自带 Kotlin 插件，需在根 `build.gradle.kts` 补。
- 部分插件把 `compileSdk` 硬编码成 34，而 `flutter_plugin_android_lifecycle` 要求 36，
  根脚本里统一抬到了 36。

云同步用例使用内存对象存储注入，**不访问真实 S3**、不读取本机填写的密钥。
PBKDF2 的正确性由 `test/kdf_test.dart` 用 Python `hashlib.pbkdf2_hmac` 的独立向量锁定；
单测把迭代次数压到 1000，全套 49 个用例约 2 秒跑完。

`tool/gen_blacklist.py` 与 `tool/gen_vectors.py` 记录了黑名单与测试向量的生成过程。

### 从上游迁移

**不兼容。** 主密码派生方式已更换，上游（v0.0.3d 及更早）创建的 `accounts_<旧uid>.db`
在本版本中打不开，云端旧前缀的对象也不会被读取。首次启动会在解锁页提示旧库的存在。
如需保留旧数据，请先在旧版本中导出，再人工核对后重建。

## 发布构建（GitHub Actions）

推送符合 **`v*`** 的 tag（例如 `v0.1.0`）时，[Release 工作流](.github/workflows/release.yml) 会：

- 在 **Windows** 上构建 Release 桌面版，并将 `runner/Release` 目录打为 **ZIP**；
- 在 **Ubuntu** 上构建 **Release APK**；

并在同一 tag 上创建 **GitHub Release**，附上上述制品（需仓库开启默认 `GITHUB_TOKEN` 写权限）。

本地手动打包示例：

```bash
flutter build windows --release
flutter build apk --release
```

> 若需上架应用商店，请在 `android/app` 中配置正式签名（见 `android/key.properties.example`）。
