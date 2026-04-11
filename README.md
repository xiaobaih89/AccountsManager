# 账号管理器（Accounts Manager）

面向 **Windows 10+** 与 **Android** 的离线优先账号与私密笔记管理：PIN 经 PBKDF2 派生密钥，数据以 AES-GCM 存入本地 SQLite，解锁后仅在内存中持有明文；支持检索、置顶、常用排序、剪贴板一键复制与超时清空、随机密码生成、**S3 兼容存储云同步**、**可迁移库**导出/导入，以及账号/笔记各 **至多一张配图**（本地加密 + 云端分文件同步）。

## 功能概览

| 能力 | 说明 |
|------|------|
| 本地加密 / 多用户 | **PIN 经 SHA-256 得到用户 ID**；本机 PBKDF2 盐为**硬编码**（全应用相同）；每位用户独立 SQLite（`accounts_<用户ID>.db`）与独立 SharedPreferences / 安全存储键；**换 PIN** 在设置中视为「切换到新账户」：复制可解密数据到新用户库并删除旧库 |
| 云路径 | 每位用户默认 S3 前缀 `accounts_manager/<用户ID>`，与不同 PIN 隔离 |
| 账号与私密笔记 | CRUD、搜索、置顶、按常用/时间排序、相对时间展示；列表不加载配图，进入详情/编辑再加载 |
| 配图（账号 / 笔记） | 每条最多 **1** 张图（JPEG/PNG/GIF）；**本地**以保险库密钥加密后存于记录；**云端**大图单独对象 `records/<guid>.img`（wire 加密），记录明文仅含 `imageMd5` 以减少重复下载；详情内缩略图限宽解码以减轻卡顿；全屏查看支持 **Android** 长按保存至系统「下载」目录（MediaStore）、**Windows** 临时文件并用系统查看器打开 |
| 剪贴板与密码 | 复制用户名/密码/条目；可配置自动清空秒数；随机密码生成 |
| 可迁移库 | 固定盐重加密导出文件，跨设备需**同一 PIN**；导入时按 GUID 合并，冲突可跳过/覆盖/保留两份（导入前尝试备份 `.preimport` 快照）；导出包含配图字段 |
| 云同步 | S3 兼容端点、SigV4、清单 + 逐条对象；远端**租约锁**防并发写；他端占用锁时前端 **SnackBar** 提示；与可迁移库共用「线路上」密钥派生；冲突策略与导入一致，支持冲突弹窗处理；支持连接探测、进入应用后尝试仅下载合并、保存条目后尝试单条上传 |
| 安全与隐私 | Windows / Android 防截图（能力范围内）；可选阻止截图开关 |

## 技术栈

Flutter 3.x、Dart 3.5+、`cryptography`（AES-GCM）、`sqlite3` + `sqlite3_flutter_libs`、`aws_signature_v4`（S3 请求签名）、`image_picker`（选图）、`media_store_plus`（Android 公共下载目录保存）、`crypto`（MD5 等）。

## 仓库与运行

仓库已包含 **`android/`**、**`windows/`** 等平台工程（Flutter 标准模板）。克隆后：

```bash
flutter pub get
flutter run -d windows
# 或连接设备后
flutter run -d <device-id>
```

### 测试

```bash
flutter test
```

云同步相关用例使用内存对象存储注入，**不访问真实 S3**、不读取本机填写的密钥。

## 发布构建（GitHub Actions）

推送符合 **`v*`** 的 tag（例如 `v0.1.0`）时，[Release 工作流](.github/workflows/release.yml) 会：

- 在 **Windows** 上构建 Release 桌面版，并将 `runner/Release` 目录打为 **ZIP**；
- 在 **Ubuntu** 上构建 **Release APK**；

并在同一 tag 上创建 **GitHub Release**，附上上述制品（需仓库开启默认 `GITHUB_TOKEN` 写权限，一般公开仓库默认即可）。

本地手动打包示例：

```bash
flutter build windows --release
flutter build apk --release
```

> **说明**：当前 Android `release` 使用调试签名配置，便于本地与 CI 直接安装；若需上架应用商店，请在 `android/app` 中配置正式签名。
