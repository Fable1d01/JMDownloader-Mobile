# JMDownloader Mobile

基于 **Flutter（Material 3）** 与 **纯 Dart 直连客户端** 构建的 Android 漫画搜索、下载与离线阅读应用。无需部署额外后端服务，在手机与平板上即可完成检索、收藏同步、并发下载/打包及本地阅读。

**最新版本**：`1.0.8` · **包名**：`com.jmdownloader.app` · **系统要求**：Android 7.0+（API 24–35）

👉 **[前往 GitHub Releases 下载最新 APK](https://github.com/Fable1d01/JMDownloader-Mobile/releases/latest)**

> [!NOTE]
> **生成式 AI 使用告示**：本仓库包含由生成式 AI 辅助编写和生成的代码与文档内容，使用或二次开发前请自行审阅与验证。

---

## 目录

- [核心特性](#核心特性)
- [安装与更新](#安装与更新)
- [功能说明](#功能说明)
- [下载目录与权限说明](#下载目录与权限说明)
- [开发、构建与发布](#开发构建与发布)
- [项目结构](#项目结构)
- [第三方许可](#第三方许可)

---

## 核心特性

| 模块 | 亮点 |
| --- | --- |
| **发现与搜索** | 综合 / 作品名 / 作者 / 标签四维检索；JM 号直达；剪贴板自动识号；继续阅读与搜索历史 |
| **详情与选章** | 实时显示章节下载状态；单章直读或批量多选下载；支持现场切换输出格式与合并策略 |
| **下载与打包** | 纯 Dart 多域名容灾直连；1–5 并发队列与单图断点续传；后台流式打包图片 / PDF / ZIP |
| **本地书库** | 下载后自动入库；支持筛选、排序、多副本管理与按目录安全批量删除 |
| **离线阅读器** | 条漫 / 翻页双模式；缩放手势、音量键与外接键盘翻页；自动预加载与阅读进度记忆 |
| **账号与安全** | 支持系统自动填充与收藏夹同步；登录会话通过 Android Keystore（AES-256-GCM）硬件级加密 |
| **界面与更新** | Material 3 全面屏适配、平板侧边导航、Android 12+ 动态取色与手动应用内更新 |

---

## 安装与更新

### 首次安装

1. 前往 [GitHub Releases](https://github.com/Fable1d01/JMDownloader-Mobile/releases/latest) 下载正式版通用安装包（如 `JMDownloader-Mobile-1.0.8.apk`）。
2. 在 Android 设备上打开 APK 完成安装。

> [!TIP]
> 若设备此前安装过旧版 Debug 签名安装包，首次切换到正式签名版前请先卸载旧版；此后使用同一正式签名的版本均支持直接覆盖升级。

### 应用内手动检查更新

应用**不会**在启动时自动检查或后台下载更新。需要更新时，请按以下步骤手动操作：

1. 打开 **我的 → 关于 → 检查更新**，查询 GitHub 最新正式版。
2. 确认下载后，可实时查看进度、取消或重试。
3. 首次使用应用内安装时，按提示在系统设置中授予「安装未知应用」权限，返回后点击 **继续安装** 并在系统弹窗中确认即可。

---

## 功能说明

### 1. 发现与搜索（「发现」页）

- **四维检索**：支持按 **综合 / 作品名 / 作者 / 标签** 筛选；在已有结果或失败状态下切换维度时会自动重新查询。
- **快捷直达**：
  - 搜索框直接输入数字或 `JM` 前缀编号（如 `123456`、`JM123456`）可直达详情页。
  - 进入发现页或从后台切回前台时，自动识别剪贴板中的 5–8 位车号并弹出快捷打开卡片（可在「我的」页关闭）。
- **继续阅读与历史**：
  - 首页顶部展示最近 5 本阅读记录（本地最多保存 50 条进度），点击直接续读；本地文件缺失时可一键清理失效记录。
  - 本地保存最近 50 条搜索历史，首页展示 12 条快捷标签，完整抽屉支持单条删除与清空。
- **快捷操作**：根据屏幕宽度自适应 2–6 列排版，长按卡片可快速按默认设置下载全本或复制 JM 号。

### 2. 本子详情与选章下载

- **信息与联动**：展示封面、标题、JM 号、页数、日期、简介、作者与标签（超过 10 个默认折叠）；点击作者或标签可直接跳转检索同类作品，右上角可复制 JM 号或原站链接。
- **状态同步与多选**：
  - 实时展示各章节的排队、下载百分比、打包及已下载格式状态；已下载的图片章节可直接点击阅读。
  - 长按章节或点击「选择」进入多选模式（支持全选 / 反选，返回键优先退出多选）。
- **灵活下载配置**：发起下载时可按需选择输出格式（**图片 / PDF / ZIP**）及是否**合并为单文件**，并可一键设为默认。

### 3. 下载管理（「下载」页）

- 导航栏实时显示进行中任务角标，页面分为 **进行中 / 已完成 / 异常** 三个视图。
- **进行中**：展示进度条、页数与百分比，支持一键取消；后台运行时通过系统前台服务在通知栏持续更新进度。
- **异常**：支持逐项重试失败任务、恢复已取消任务，或一键批量重试所有失败任务。
- **已完成**：
  - 图片格式点击直入内置阅读器并恢复进度；PDF / ZIP 通过系统 `FileProvider` 调用外部应用打开。
  - 支持在文件管理器中定位目录、重新下载、左滑删除记录（4 秒内可撤销）或清空历史——**删除记录不会删除本地文件**。

### 4. 本地书库（「书库」页）

- **自动入库与整理**：下载完成后自动入库，支持手动重新扫描目录、按标题或 JM 号搜索，以及在网格/列表视图间切换。
- **排序与筛选**：支持按最近下载、最近阅读、作品名称、占用空间排序，并按 **未读 / 阅读中 / 已读** 筛选（布局与排序偏好自动持久化）。
- **阅读与目录入口**：有本地进度时点击作品直接续读；点击目录图标可选择章节或打开导出文件。
- **安全批量删除**：长按或点击右上角「多选」可批量管理（「全选」仅作用于当前筛选结果）；支持同一作品多副本按目录分别勾选。删除前会明确展示目录、文件数与占用空间，永久删除会清理所选目录内的图片、导出文件、章节清单与对应阅读进度，但不影响下载历史和未选副本。

### 5. 离线漫画阅读器

- **阅读模式**：支持 **条漫（纵向连续滚动）** 与 **翻页（横向逐页滑动）**，切换模式时自动保持当前页码。
- **手势与按键**：
  - 支持双指缩放（1.0x–3.0x）与双击 2.2x 放大/还原；条漫模式下放大后自动锁定列表滚动并切换为画面平移。
  - 支持点击左右 30% 边缘翻页（可关闭）、点击中央切换沉浸式全屏，以及音量键、外接键盘方向键 / PageUp / PageDown 翻页。
- **阅读体验**：支持底部滑块精确跳页、章节切换与目录抽屉、三种背景色调（**纯黑 / 深灰 / 暖白**）、屏幕常亮，以及调用外部应用打开当前图片或目录。

### 6. 账号收藏与个性化设置（「收藏」/「我的」页）

- **账号与收藏**：支持系统密码自动填充与显隐切换（密码仅用于当次登录，不在本地留存）；登录后可按「全部」或自定义收藏夹浏览作品。
- **响应式与主题**：全面屏 Edge-to-Edge 适配，窄屏使用底部导航栏，平板/横屏（宽度 ≥ 600dp）自动切换为侧边导航栏；支持跟随系统 / 浅色 / 深色主题与 Android 12+ Material You 动态取色。
- **设置与缓存**：所有下载设置修改后自动防抖保存，支持自定义保存路径（含目录边界与符号链接校验）和并发数（1–5）；支持查看并一键清理封面缓存（默认保留 7 天、上限 500 张，不影响已下载漫画）。

<details>
<summary><strong>展开查看：底层引擎与安全实现细节（开发者参考）</strong></summary>

- **直连与容灾**：纯 Dart 实现 API 签名与响应解密；初始化自动刷新可用 API 域名列表，接口与图片请求均支持多域名轮询容灾。
- **并发与恢复**：默认 2 并发（可设 1–5），同本子任务自动串行防冲突；单次任务超过 20,000 页时提示分章下载。单图下载采用 `.part` 临时文件原子落盘，重启或重试时自动校验已完成页面实现单图级断点续传；应用重启后自动恢复未完成队列。
- **图片反混淆与解码**：自动解析章节 `scramble_id`，在独立 Isolate 中完成混淆图分块还原与转码（JPG / PNG / WebP），解码前执行体积与分辨率安全校验；阅读器按屏幕宽度与 DPR 动态降采样（360–1440px）并预加载相邻页（前 1 页、后 2 页）。
- **低内存流式打包**：独立后台 Isolate 执行打包，支持中途取消与 `.part` 原子落盘并自动清理临时目录。ZIP 使用 Store 无压缩流式归档；PDF 生成无边距页面，JPEG 原流直接 `DCTDecode` 写入免重编码，其余格式使用 `FlateDecode`。
- **会话安全**：Android 端通过原生 `SessionVault` 调用 `AndroidKeyStore`（AES-256-GCM）加密存储会话凭证，文件保存在不参与系统云备份的 `noBackupFilesDir`，退出登录时同步销毁密钥与会话文件。

</details>

---

## 下载目录与权限说明

### 默认存储结构

默认保存路径为 `<ExternalStorage>/JMDownloader`（可在 **我的 → 保存位置** 中自定义）：

```text
<保存目录>/
└── <本子标题>_JM<本子ID>/
    ├── 01_<章节名>_P<章节ID>/          # 图片模式：按章节分文件夹存放页图
    │   ├── 00001.jpg
    │   └── 00002.jpg
    ├── 01_<章节名>_P<章节ID>.pdf        # PDF / ZIP 未合并：按章节输出独立文件
    ├── <本子标题>_JM<本子ID>.pdf        # PDF / ZIP 全本合并：输出单文件
    └── JM<本子ID>-P<章节ID>.zip         # PDF / ZIP 选章合并（多章时带章节摘要）
```

### Android 权限说明

以下权限声明于 [`AndroidManifest.xml`](android/app/src/main/AndroidManifest.xml)：

| 权限 | 用途 |
| --- | --- |
| `INTERNET` | 直连请求接口、拉取更新信息及下载封面与漫画图片 |
| `FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_DATA_SYNC` | 通过前台服务在后台稳定执行下载与 PDF/ZIP 打包任务 |
| `POST_NOTIFICATIONS` | 在 Android 13+ 上展示下载进度与完成/失败结果通知 |
| `REQUEST_INSTALL_PACKAGES` | 用于应用内手动检查更新后拉起系统安装器安装新版本 APK |

---

## 开发、构建与发布

### 环境要求

- **Flutter**：`3.41.8`（Dart `3.11.5`）
- **JDK**：`17`
- **Android SDK**：minSdk `24`（Android 7.0），targetSdk `35`（Android 15）

可通过 `flutter doctor -v` 检查本地环境。

### 常用命令

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

Release APK 产物路径：`build/app/outputs/flutter-apk/app-release.apk`。

### 正式签名配置

Release 构建强制要求正式签名（缺少配置时 Gradle 会直接报错中止，不会静默回退到 Debug 签名）。读取优先级从高到低如下：

1. **环境变量（推荐用于 CI）**：
   - `ANDROID_KEYSTORE_PATH`：指向仓库外的 keystore 文件路径
   - `ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`
2. **自定义配置文件路径**：通过环境变量 `JMDOWNLOADER_SIGNING_PROPERTIES` 指定仓库外的 `key.properties`。
3. **默认本地路径**：将 `android/key.properties.example` 复制到仓库外的 `~/.jmdownloader-mobile/key.properties` 并填写配置（其中相对 keystore 路径以该文件所在目录为基准）。

<details>
<summary><strong>展开查看：首次生成正式密钥示例与安全提示</strong></summary>

生成 PKCS#12 密钥（RSA 2048，有效期 10000 天）：

```sh
mkdir -p "$HOME/.jmdownloader-mobile/keystore"
keytool -genkeypair -v \
  -keystore "$HOME/.jmdownloader-mobile/keystore/release.jks" \
  -storetype PKCS12 \
  -keyalg RSA -keysize 2048 \
  -validity 10000 \
  -alias jmdownloader-release
```

- `*.jks`、`*.keystore` 与 `key.properties` 已加入 `.gitignore`，**切勿提交到仓库**，请务必做好离线备份。

</details>

### GitHub Release 发布规范

应用内更新模块会对安装包执行严格校验，发布新版本时请遵循以下要求：

- **版本递增**：使用递增的三段式版本号（`versionName`，如 `1.0.8`）与递增的 Android `versionCode`，并沿用原正式签名。
- **标签与附件命名**：例如标签 `v1.0.8` 对应通用 APK 附件 `JMDownloader-Mobile-1.0.8.apk`（需上传为正式 Release 附件并设为 **Latest**）。
- **完整性校验**：客户端依赖 GitHub 提供的 SHA-256 摘要，会拒绝缺失校验信息、包名不符、签名不一致或版本未递增的安装包。

---

## 项目结构

<details>
<summary><strong>展开查看：源码目录树</strong></summary>

```text
lib/
├── main.dart                          # 应用入口
├── app/                               # MaterialApp 封装、主题 Token、错误文案与下载状态映射
├── features/                          # 状态控制器与领域模型（搜索/历史、详情、收藏、下载、设置）
├── infrastructure/
│   ├── github_app_update.dart         # GitHub Release 手动检查更新、下载与 SHA-256 校验
│   └── jm_direct/                     # 纯 Dart 直连层与核心基础设施
│       ├── jm_mobile_client.dart      # 移动端 API 客户端、多域名容灾与会话管理
│       ├── jm_crypto.dart             # 接口签名与响应解密
│       ├── jm_cookie_jar.dart         # Cookie 持久化与作用域管理
│       ├── jm_image_decoder.dart      # Isolate 图片反混淆与转码
│       ├── jm_download_engine.dart    # 并发下载队列、断点恢复与调度引擎
│       ├── jm_packager.dart           # 后台 Isolate 流式 ZIP/PDF 打包器
│       ├── jm_download_layout.dart    # 下载目录与章节命名规则
│       ├── jm_download_root.dart      # 下载根目录边界与符号链接校验
│       ├── jm_chapter_manifest.dart   # 章节本地清单管理
│       ├── local_library.dart         # 本地书库扫描与聚合
│       ├── local_album_index.dart     # 本地作品索引
│       ├── library_deletion.dart      # 书库多副本目录安全删除
│       ├── jm_direct_store.dart       # 本地设置存储与 Keystore 会话桥接
│       ├── jm_task_store.dart         # 下载任务持久化
│       ├── local_file_opener.dart     # 本地文件与外部应用/目录拉起
│       └── android_foreground_bridge.dart # Android 前台服务与通知通道桥接
└── ui/mobile/                         # Material 3 移动端页面与组件
    ├── mobile_app.dart                # 运行时初始化、动态取色与全局配置注入
    ├── mobile_shell.dart              # 响应式主壳（NavigationBar / NavigationRail）
    ├── mobile_discover_page.dart      # 发现页
    ├── mobile_album_detail_page.dart  # 本子详情页与下载选项面板
    ├── mobile_favorites_page.dart     # 收藏页与登录卡片
    ├── mobile_downloads_page.dart     # 下载页
    ├── mobile_library_page.dart       # 本地书库页
    ├── mobile_comic_reader_page.dart  # 内置离线漫画阅读器
    ├── mobile_profile_page.dart       # 我的页
    ├── mobile_update_dialog.dart      # 应用内更新弹窗
    ├── mobile_preferences.dart        # 界面与阅读偏好存储
    ├── reading_progress_store.dart    # 本地阅读进度存储
    └── widgets/                       # 通用移动端组件（网格、图片、确认弹窗、状态视图）

android/app/src/main/kotlin/com/jmdownloader/jmdownloader_app/
├── MainActivity.kt                    # Edge-to-Edge、文件/目录打开与平台通道分发
├── DownloadForegroundService.kt       # dataSync 前台下载服务与通知管理
├── SessionVault.kt                    # AndroidKeyStore（AES-GCM）加密会话存储
└── AppUpdateInstaller.kt              # APK 安装权限检查、签名校验与安装拉起

test/                                  # 协议、下载引擎、打包器、书库、更新、安全存储与 UI 测试
```

</details>

---

## 第三方许可

应用的直连协议、加解密与图片反混淆逻辑参考了 [`JMComic-Crawler-Python`](https://github.com/hect0x7/JMComic-Crawler-Python)（MIT License），完整第三方许可文本见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
