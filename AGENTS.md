# AGENTS.md

给在本仓库工作的 AI 代理和协作者看的约定。**动手前先读完这一页。**

---

## 一、提交前必须清理敏感信息（硬性要求）

本仓库是**公开**的，**推上去就撤不回来**。任何提交前都必须做这一步。

### 禁止进入仓库的内容

| 类别 | 例子 |
|---|---|
| 真实服务器地址 | 自建域名、内网域名、带端口的具体 endpoint |
| 公网 / 内网 IP | `192.168.*`、`10.*`、真实公网 IP |
| 凭证 | Access Key、Secret Key、token、密码、私钥、keystore |
| 本机路径 | `C:\Users\<真实用户名>\...`、`/home/<用户名>/...` |
| 个人信息 | 真实邮箱、手机号、姓名 |

### 允许的写法

示例、测试向量、文档一律使用中性占位：

```
https://s3.example.com:9000
AKIDEXAMPLE1234567890
SecretKeyExample0123456789abcdef
```

### 提交前扫描

```bash
# 按需补充你要防的域名 / 前缀
git grep -n -i -E '你的域名|192\.168\.|10\.[0-9]+\.[0-9]+\.[0-9]+|AKIA[0-9A-Z]{16}|gh[pous]_[A-Za-z0-9]{20,}' HEAD
```

命中就必须先改再提交。**"只改后续提交"是无效的** —— 旧提交仍然留在历史里，
必须重写历史才能真删掉（成本很高，见下）。

### 已经混进历史了怎么办

只能重写历史 + 强制推送（把 `你的域名` 换成要清除的串，建议先用
`git log --all -S'你的域名'` 确认影响范围）：

```bash
git filter-branch --tree-filter \
  "git grep -l -I '你的域名' | xargs -r sed -i 's|你的域名|s3.example.com|g'" \
  --tag-name-filter cat -- --all

git for-each-ref --format='%(refname)' refs/original/ | xargs -n1 git update-ref -d
git reflog expire --expire=now --all && git gc --prune=now
git push --force origin master && git push --force origin --tags
```

注意代价：所有后续提交的 SHA 都会变，tag 和 release 要重新处理；
别人已有的 clone / fork 不受影响；GitHub 上的旧对象要过一段时间才会被回收。

**所以：与其事后重写，不如提交前扫一遍。**

---

## 二、改动流程

1. 改代码
2. 本地跑通：
   ```bash
   flutter analyze          # 必须 0 error
   flutter test             # 必须全绿
   flutter build windows --release   # 或 apk，视改动范围
   ```
3. **把产物交给用户试用**
4. 用户明确确认后，才执行 `git commit` / `push` / 打 tag / 发 Release

未经确认的改动保持在工作区未提交状态。

---

## 三、不要提交的东西

已经在 `.gitignore` 里，但提交前顺手确认一眼：

- `android/key.properties`、`*.jks`、`*.keystore` —— 签名材料
- `build/`、`.dart_tool/`、`dist/` —— 构建产物
- 任何本地配置文件

---

## 四、测试向量的特殊性

`tool/` 与 `test/` 里的"配置链接"测试向量是**逐字节固定**的：
端点、密钥、密文、tag、链接 SHA256 互相对应，任何一项改动都要全部重算。

三套实现必须一致（Dart / Python / Node）：

```bash
dart run tool/gen_config_link_vector.dart     # 生成基准向量
python tool/sync_config_link.py --self-test   # Python 侧校验
node tool/verify_config_link_vector.js        # Node 侧交叉验证
python tool/amcfg.py --self-test              # CLI 侧校验
```

改端点后如果不同步重算，测试会失败 —— 这正是**占位地址必须整套替换**的原因。

---

## 五、这个项目的几个背景

- 主密码不落盘，所有记录 AES-256-GCM 加密；改密码会换 uid 和库文件名
- 云同步与群聊使用不同的桶，互不干扰
- Windows / Android 双端；发布走 GitHub Actions，推 `v*` tag 触发
- 数据库写入失败有自愈逻辑，出问题时先看 `%APPDATA%\cn.zhuzijun\accounts_manager\*.diagnosis.txt`
