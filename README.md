# JMDownloader Mobile

JMDownloader 的 Android 移动端应用（包名 `com.jmdownloader.app`，当前版本 `1.0.1`），基于 Flutter（Material 3）与纯 Dart 直连客户端构建。无需部署额外后端服务，即可在手机与平板上直接完成搜索发现、详情查看、账号收藏同步、多任务并发下载/打包及本地离线漫画阅读。

[下载 Android 发行版（APK）](https://github.com/Fable1d01/JMDownloader-Mobile/releases/latest)

> [!NOTE]
> **生成式 AI 使用告示**：本仓库包含由生成式 AI 辅助编写和生成的代码与文档内容，使用或二次开发前请自行审阅与验证。

## 功能概览

- **发现与搜索**：支持综合/作品名/作者/标签四类检索、JM 号直达、剪贴板自动识号、继续阅读工作台与本地搜索历史管理。
- **本子详情与选章下载**：支持作者/标签一键跳转检索、实时章节下载状态、单章操作菜单与多选批量下载，支持自定义输出格式与合并选项。
- **账号与收藏同步**：支持系统密码自动填充、Android Keystore（AES-256-GCM）硬件级加密会话持久化，以及按收藏夹分类浏览。
- **并发下载引擎与流式打包**：纯 Dart 直连、多域名容灾、独立 Isolate 图片反混淆与转码、单图断点续传、低内存流式 ZIP/PDF 打包及 Android 前台服务通知。
- **内置离线漫画阅读器**：支持条漫/翻页双模式、双指/双击缩放、音量键及外接键盘翻页、相邻页预加载、三种背景色调、屏幕常亮与自动进度记忆。
- **Material 3 与个性化设置**：全面屏 Edge-to-Edge 适配、手机/平板自适应导航、浅色/深色主题与 Android 12+ 动态取色（Material You）、封面缓存管理。

---

## 功能详细介绍

### 1. 发现与搜索（「发现」页）

- **多类型检索**：提供 **综合**、**作品名**、**作者**、**标签** 四个筛选维度；在已有结果或失败状态下切换类型时，会自动按新类型重新发起检索。
- **JM 号直达**：在搜索框输入纯数字或带 `JM` 前缀的编号（如 `JM123456` 或 `123456`）可直接跳转对应本子详情页；通过关键词接口返回车号重定向时也会自动展示目标本子。
- **剪贴板智能识别**：进入发现页或从后台切回前台时，自动识别剪贴板中的 5~8 位数字编号、`JM` 标签或“车号”格式文本，并在空闲工作台展示一键打开提示卡片（可在「我的」页关闭）。
- **继续阅读工作台**：空闲页顶部横向展示近期阅读记录（工作台展示最近 5 本，本地最多保留 50 条进度），显示封面、标题及上次阅读的章节与页码，点击即可续读；若本地文件已丢失，可一键移除对应记录。
- **搜索历史管理**：本地持久化记录关键词与 JM 号查询历史（最多 50 条）。工作台展示最近 12 条快捷标签，点击历史图标可打开完整记录抽屉（含类型图标与相对时间），支持点击复查、单条删除以及二次确认清空。
- **自适应网格与快捷操作**：搜索结果根据屏幕宽度自适应 2~6 列排版，支持下拉刷新与触底自动加载下一页；长按任意本子卡片可唤出底部操作面板，支持按默认配置**快速下载全部**或**复制 JM 号**。

### 2. 本子详情与选章下载

- **信息展示与联动检索**：折叠标题栏搭配封面 Hero 转场动画，展示封面、标题、JM 号、总页数、发布/更新日期、可展开/收起的简介、作者列表与标签列表（超过 10 个标签默认折叠，支持一键展开）。点击任意作者或标签芯片可直接跳回发现页搜索同类作品；右上角菜单支持复制 JM 号或原站链接。
- **章节状态同步**：章节列表实时监听下载引擎状态，显示排队中、下载进度百分比、打包中以及已下载的输出格式标记。
- **单章操作与批量多选**：
  - 点击章节弹出菜单：已下载为图片格式的章节可直接选择「阅读本章」直达对应章节，同时支持「下载本章」、「进入多选模式」和「复制章节 ID」。
  - 长按章节或点击列表右上角「选择」进入多选模式，顶部提供**全选**与**反选**按钮，系统返回键会优先退出选择模式。
- **下载选项面板**：针对全本或所选章节发起下载时，可现场选择输出格式（**图片 / PDF / ZIP**）以及 PDF/ZIP 是否**合并为单个文件**，并可勾选**设为默认格式**同步写入设置。

### 3. 账号与收藏同步（「收藏」页）

- **登录体验**：支持系统密码自动填充（Autofill）与密码显隐切换；密码仅用于当次登录请求，不会以明文或密文形式保存在本地。
- **系统级加密会话**：登录成功后，Android 端通过原生 `SessionVault` 调用 **Android Keystore（AES-256-GCM）** 加密保存会话凭证，文件存放在不参与系统云备份的 `noBackupFilesDir`；退出登录时同步清理 Keystore 密钥与本地会话文件。
- **收藏夹筛选与浏览**：支持按账号下的「全部」与各个自定义收藏夹分类筛选，同样支持下拉刷新、触底加载更多与长按快速下载。

### 4. 下载引擎、打包与任务管理（「下载」页）

- **纯 Dart 直连与多域名容灾**：客户端初始化时自动拉取并更新最新 API 域名列表，接口请求与图片下载均支持多域名自动轮询切换；同时自动同步服务端推荐版本号与会话 Cookie。
- **后台 Isolate 图片反混淆与转码**：自动解析章节 `scramble_id`，在独立 Isolate 中完成混淆图片的垂直分块还原，保持 UI 流畅不卡顿。支持转码为 **JPG**（体积更小、PDF/ZIP 打包最快）、**PNG**（无损画质）或 **WebP** 策略，并在解码前进行文件体积与分辨率安全校验。
- **多任务并发与断点恢复**：
  - 支持配置 1~5 个并发下载任务（默认 2 个），同一本子自动串行排队以避免文件写入冲突；单次任务超过 20,000 页时提示分章下载。
  - 支持**单图级断点续传与完整性校验**：重新启动任务时自动校验已落盘图片，完整页面直接跳过；单图下载先写入 `.part` 临时文件再原子重命名。
  - 应用重启后自动扫描任务存储，将未完成的排队中或执行中任务重新入队恢复。
- **低内存流式 ZIP / PDF 打包**：
  - 在独立后台 Isolate 中执行流式打包，支持随时取消及 `.part` 临时文件原子落盘，打包完成后自动清理临时工作目录。
  - **ZIP 模式**：采用 Store 无压缩流式归档，降低内存峰值与 CPU 耗时。
  - **PDF 模式**：生成无边距全屏页面 PDF，JPEG 图片直接以 `DCTDecode` 原始流写入（无需二次解码重编码），其余格式按 `FlateDecode` 写入。
  - 支持按章节分别打包，或合并为单本文件（选章合并时自动按选中章节生成区分文件名）。
- **Android 前台服务与通知**：任务运行期间通过原生 `DownloadForegroundService`（`dataSync` 类型前台服务）持续在通知栏显示进度条、当前阶段（下载 / 打包 PDF / 打包 ZIP）与进行中任务数；任务完成或失败后推送结果通知，点击通知可直接回到应用。
- **任务队列与历史管理**：
  - 底部/侧边导航栏的「下载」图标实时展示进行中任务数量角标；页面分为「进行中」与「已完成」两个视图。
  - **进行中**：显示封面缩略图、线性进度条、已下载/总页数与百分比，支持一键取消任务。
  - **已完成**：点击图片格式任务可直接进入内置阅读器并恢复阅读进度；点击 PDF/ZIP 任务通过 `FileProvider` 调起外部阅读或解压应用（含多个输出文件时弹出选择列表）。卡片同时展示当前阅读进度，菜单支持在文件管理器中打开目录、重新下载、左滑删除记录（提供 4 秒撤销操作）以及顶部一键清空历史（均不删除本地已下载文件）。

### 5. 内置离线漫画阅读器

- **双模式阅读**：支持 **条漫（纵向连续滚动）** 与 **翻页（横向逐页滑动）**，在阅读设置中切换模式时自动定位并保持当前页码。
- **缩放与手势解耦**：支持双指捏合缩放（1.0x~3.0x）及双击 2.2x 放大/还原；条漫模式下放大后自动接管平移手势并锁定纵向翻滚，还原后恢复列表滚动。支持点击屏幕左右 30% 边缘翻页（可关闭），点击中央区域切换沉浸式全屏界面（隐藏系统栏与顶底控制栏）。
- **硬件按键支持**：支持音量加/减键上下翻页，亦支持外接键盘方向键与 PageUp/PageDown 翻页。
- **降采样与相邻页预加载**：根据设备屏幕宽度与 DPR 动态计算解码宽度（360~1440px）降低内存占用，并在翻页时自动预加载相邻页面（前 1 页与后 2 页）。
- **进度与章节跳转**：底部进度滑块支持精确跳页，多章节本子支持上一章/下一章切换及目录抽屉快速跳转；翻页与退出时自动防抖保存阅读进度。
- **阅读设置与快捷工具**：内置设置抽屉可实时切换阅读模式、背景色调（**纯黑 / 深灰 / 暖白**）、边缘点击翻页与**保持屏幕常亮**（Wakelock）；顶部栏提供使用外部应用打开当前图片或在文件管理器中打开本子目录的快捷入口。

### 6. 界面体验与偏好设置（「我的」页）

- **Material 3 与响应式布局**：全面启用 Edge-to-Edge 全面屏适配；窄屏设备采用底部 `NavigationBar`，平板或横屏设备（宽度 ≥ 600dp）自动切换为侧边 `NavigationRail`。在根页面按返回键先切回「发现」页，在「发现」页 2 秒内连按两次返回键退出应用。
- **主题与动态取色**：支持 **跟随系统 / 浅色 / 深色** 三种主题模式，并在 Android 12 及以上版本支持跟随系统壁纸的 **Material You 动态取色**开关。
- **即时自动保存的下载设置**：修改配置后自动防抖保存（无需额外点击保存按钮），包括保存位置（支持系统目录选择器或手动路径输入，并校验下载根目录不越界且不经过符号链接）、默认输出格式、图片转码格式、PDF/ZIP 默认合并开关及同时下载任务数（1~5）。
- **封面缓存管理**：网络封面使用独立磁盘缓存（默认保留 7 天、上限 500 张），在「我的」页可查看缓存占用体积并一键清理（不影响本地已下载漫画文件）。
- **版本与开源信息**：动态读取展示当前应用版本，并提供开源组件许可查看页面。

---

## 下载目录与文件组织

- **默认保存路径**：Android 设备上的应用外部存储专属目录 `<ExternalStorage>/JMDownloader`（可在「我的 → 保存位置」中自定义）。
- **文件命名与结构示例**：

```text
<保存目录>/
└── <本子标题>_JM<本子ID>/
    ├── 01_<章节名>_P<章节ID>/          # 图片模式：按章节分文件夹存放页图
    │   ├── 00001.jpg
    │   └── 00002.jpg
    ├── 01_<章节名>_P<章节ID>.pdf        # PDF/ZIP 未合并：按章节输出独立文件
    ├── <本子标题>_JM<本子ID>.pdf        # PDF/ZIP 全本合并：输出单文件
    └── JM<本子ID>-P<章节ID>.zip         # PDF/ZIP 选章合并（多章时带章节摘要）
```

---

## 项目结构

```text
lib/
├── main.dart                         # 应用入口（启动 MobileJmBootstrap）
├── app/                              # MaterialApp 封装、主题 Token、错误文案与下载状态映射
├── features/                         # 业务状态控制器与模型（搜索/历史、详情、收藏、下载、设置）
├── infrastructure/jm_direct/         # 纯 Dart 直连层与核心基础设施
│   ├── jm_mobile_client.dart         # JM 移动端 API 客户端、多域名更新与容灾、会话管理
│   ├── jm_crypto.dart                # 接口签名与响应解密
│   ├── jm_cookie_jar.dart            # Cookie 持久化与作用域管理
│   ├── jm_image_decoder.dart         # Isolate 图片反混淆与格式转码
│   ├── jm_download_engine.dart       # 多任务并发队列、断点恢复与调度引擎
│   ├── jm_packager.dart              # 后台 Isolate 流式 ZIP/PDF 打包器
│   ├── jm_download_layout.dart       # 下载目录与章节命名规则
│   ├── jm_download_root.dart         # 下载根目录安全边界与符号链接校验
│   ├── jm_direct_store.dart          # 本地设置存储与 Android Keystore 会话桥接
│   ├── jm_task_store.dart            # 下载任务列表 JSON 持久化
│   ├── local_file_opener.dart        # 本地章节文件扫描与外部应用/目录拉起
│   └── android_foreground_bridge.dart# Android 前台服务与系统通知平台通道桥接
└── ui/mobile/                        # Material 3 移动端页面与组件
    ├── mobile_app.dart               # 运行时初始化、动态取色与全局配置注入
    ├── mobile_shell.dart             # 响应式主壳（NavigationBar / NavigationRail）
    ├── mobile_discover_page.dart     # 发现页（搜索、剪贴板识号、继续阅读、历史）
    ├── mobile_album_detail_page.dart # 本子详情页与下载选项面板
    ├── mobile_favorites_page.dart    # 收藏页与账号登录卡片
    ├── mobile_downloads_page.dart    # 下载页（进行中 / 已完成管理）
    ├── mobile_comic_reader_page.dart # 内置离线漫画阅读器
    ├── mobile_profile_page.dart      # 我的页（设置、缓存、关于）
    ├── mobile_preferences.dart       # 界面与阅读偏好控制器及存储
    └── reading_progress_store.dart   # 本地阅读进度持久化（最多 50 条）

android/app/src/main/kotlin/com/jmdownloader/jmdownloader_app/
├── MainActivity.kt                   # Edge-to-Edge 初始化、文件/目录打开与平台通道分发
├── DownloadForegroundService.kt      # dataSync 前台下载服务与进度/结果通知管理
└── SessionVault.kt                   # 基于 AndroidKeyStore 的 AES-GCM 加密会话存储

test/                                 # 直连协议、下载引擎、打包器、恢复、安全存储与 UI 测试
```

---

## Android 权限说明

在 [`android/app/src/main/AndroidManifest.xml`](android/app/src/main/AndroidManifest.xml) 中声明了以下权限：

| 权限 | 用途 |
| --- | --- |
| `INTERNET` | 直连请求 JM 接口与下载封面及漫画图片 |
| `FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_DATA_SYNC` | 在后台持续执行漫画下载与 PDF/ZIP 打包任务 |
| `POST_NOTIFICATIONS` | 在 Android 13 及以上系统展示下载进度与完成/失败通知 |

---

## 开发与构建

### 环境要求

- **Flutter**：3.41.8（Dart 3.11.5）
- **JDK**：17
- **Android SDK**：最低支持 Android 7.0（API 24），目标版本 Android 15（API 35）

可用 `flutter doctor -v` 检查本地 Android 工具链配置。

### 常用命令

在仓库根目录执行：

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

### 构建产物与签名说明

- Release APK 输出路径：`build/app/outputs/flutter-apk/app-release.apk`
- 包名（`applicationId`）：`com.jmdownloader.app`
- Release 构建已配置为正式签名，读取顺序为**环境变量优先、本地配置文件回退**：
  - 本地开发：将 `android/key.properties.example` 复制到仓库外的 `~/.jmdownloader-mobile/key.properties`，再填写仓库外的密钥路径、别名与密码。相对密钥路径以该配置文件所在目录为基准。
  - 自定义配置路径：将 `JMDOWNLOADER_SIGNING_PROPERTIES` 指向仓库外的配置文件。
  - CI / 自动化构建：用 `ANDROID_KEYSTORE_PATH` 指定仓库外的密钥文件，并通过 `ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD` 提供凭据。
  - 若缺少正式签名配置而执行 Release 构建，Gradle 会直接报错中止，不会静默回退到 debug 签名。
- 首次生成正式密钥示例（PKCS#12，RSA 2048，有效期 10000 天）：

```sh
mkdir -p "$HOME/.jmdownloader-mobile/keystore"
keytool -genkeypair -v -keystore "$HOME/.jmdownloader-mobile/keystore/release.jks" -storetype PKCS12 -keyalg RSA -keysize 2048 -validity 10000 -alias jmdownloader-release
```

- 安全与升级提示：
  - `*.jks`、`*.keystore` 与 `key.properties` 已在 `.gitignore` 中忽略，切勿提交到仓库，请妥善做好离线备份。
  - 若设备此前安装过旧版 debug 签名 APK，首次切换为正式签名版前需先卸载旧版再安装；后续正式版本只要使用同一把私钥签名即可直接覆盖更新。

---

## 第三方许可

应用的直连协议、加解密与图片反混淆逻辑参考了 [`JMComic-Crawler-Python`](https://github.com/hect0x7/JMComic-Crawler-Python)（MIT License），完整第三方许可文本见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
