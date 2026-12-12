import 'dart:io';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/jm_helper_material_app.dart';
import '../../features/album_detail/album_detail_controller.dart';
import '../../features/download/download_controller.dart';
import '../../features/favorites/favorites_controller.dart';
import '../../features/search/search_controller.dart';
import '../../features/search/search_history_store.dart';
import '../../features/settings/settings_controller.dart';
import '../../infrastructure/jm_direct/android_foreground_bridge.dart';
import '../../infrastructure/jm_direct/jm_direct_api.dart';
import '../../infrastructure/jm_direct/jm_direct_store.dart';
import '../../infrastructure/jm_direct/jm_download_engine.dart';
import '../../infrastructure/jm_direct/jm_foreground_bridge.dart';
import '../../infrastructure/jm_direct/jm_mobile_client.dart';
import '../../infrastructure/jm_direct/jm_task_store.dart';
import '../../infrastructure/jm_direct/local_library.dart';
import 'mobile_preferences.dart';
import 'mobile_shell.dart';
import 'mobile_theme.dart';
import 'reading_progress_store.dart';
import 'widgets/jm_network_image.dart';
import 'widgets/mobile_status_view.dart';

class _MobileRuntime {
  const _MobileRuntime({
    required this.api,
    required this.engine,
    required this.library,
    required this.historyStore,
    required this.preferencesController,
    required this.readingProgressController,
  });

  final JmDirectApi api;
  final JmDownloadEngine engine;
  final LocalLibrary library;
  final SearchHistoryStore historyStore;
  final MobilePreferencesController preferencesController;
  final ReadingProgressController readingProgressController;
}

/// 初始化移动端的直连客户端、下载引擎和本地存储。
class MobileJmBootstrap extends StatefulWidget {
  const MobileJmBootstrap({super.key});

  @override
  State<MobileJmBootstrap> createState() => _MobileJmBootstrapState();
}

class _MobileJmBootstrapState extends State<MobileJmBootstrap> {
  // A remounted root must wait until the former engine has released its files.
  static Future<void> _previousShutdown = Future<void>.value();
  late Future<_MobileRuntime> _runtimeFuture;
  _MobileRuntime? _runtime;

  @override
  void initState() {
    super.initState();
    _runtimeFuture = _initRuntime();
  }

  Future<_MobileRuntime> _initRuntime() async {
    final sep = Platform.pathSeparator;
    final dataDir = await getApplicationSupportDirectory();
    final String defaultDownloadDir;
    if (Platform.isAndroid) {
      final base =
          await getExternalStorageDirectory() ??
          await getApplicationDocumentsDirectory();
      defaultDownloadDir = '${base.path}${sep}JMDownloader';
    } else {
      defaultDownloadDir = '${dataDir.path}${sep}downloads';
    }

    final store = JsonFileDirectStore(
      directory: dataDir,
      defaultDownloadDir: defaultDownloadDir,
    );
    await _previousShutdown;
    await store.prepare();
    final client = JmMobileClient();
    final taskStore = JsonFileTaskStore(directory: dataDir);
    final JmForegroundServiceBridge foregroundBridge = Platform.isAndroid
        ? AndroidForegroundServiceBridge()
        : const NoopForegroundServiceBridge();
    late final LocalLibrary library;
    final engine = JmDownloadEngine(
      onDownloadCompleted: (task) => library.record(task),
      client: client,
      settingsStore: store,
      taskStore: taskStore,
      defaultDownloadDir: defaultDownloadDir,
      foregroundBridge: foregroundBridge,
    );
    library = LocalLibrary(
      directory: dataDir,
      defaultRoot: defaultDownloadDir,
      withIdleAlbum: engine.withIdleAlbum,
    );
    final api = JmDirectApi(
      client: client,
      store: store,
      downloadBackend: engine,
    );
    final historyStore = JsonFileSearchHistoryStore(directory: dataDir);
    final preferencesController = MobilePreferencesController(
      store: JsonFileMobilePreferencesStore(directory: dataDir),
    );
    final readingProgressController = ReadingProgressController(
      store: JsonFileReadingProgressStore(directory: dataDir),
    );
    await Future.wait([
      preferencesController.load(),
      readingProgressController.load(),
      library.restore(),
    ]);

    final runtime = _MobileRuntime(
      api: api,
      engine: engine,
      library: library,
      historyStore: historyStore,
      preferencesController: preferencesController,
      readingProgressController: readingProgressController,
    );
    if (!mounted) {
      preferencesController.dispose();
      readingProgressController.dispose();
      engine.dispose();
      library.dispose();
      api.close();
      return runtime;
    }
    _runtime = runtime;
    try {
      await engine.listDownloads();
    } catch (_) {
      preferencesController.dispose();
      readingProgressController.dispose();
      engine.dispose();
      library.dispose();
      api.close();
      _runtime = null;
      rethrow;
    }
    return runtime;
  }

  @override
  void dispose() {
    final runtime = _runtime;
    if (runtime != null) {
      _previousShutdown = runtime.engine.shutdown().then<void>(
        (_) {},
        onError: (Object _) {},
      ).then((_) => runtime.library.idle).whenComplete(runtime.library.dispose);
      runtime.preferencesController.dispose();
      runtime.readingProgressController.dispose();
      runtime.api.close();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_MobileRuntime>(
      future: _runtimeFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          final isFormatError = snapshot.error is FormatException;
          final detail = snapshot.error.toString();
          return JmHelperMaterialApp(
            theme: buildMobileLightTheme(),
            darkTheme: buildMobileDarkTheme(),
            home: Scaffold(
              body: Builder(
                builder: (innerContext) => MobileStatusView(
                  icon: Icons.storage_outlined,
                  isError: true,
                  message: isFormatError ? '下载历史无法读取，原文件已保留' : '本地存储初始化失败',
                  subtitle: detail,
                  action: Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        onPressed: () =>
                            setState(() => _runtimeFuture = _initRuntime()),
                        icon: const Icon(Icons.refresh),
                        label: const Text('重试'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: detail));
                          ScaffoldMessenger.of(innerContext).showSnackBar(
                            const SnackBar(content: Text('已复制错误信息')),
                          );
                        },
                        icon: const Icon(Icons.copy_outlined),
                        label: const Text('复制错误详情'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }
        final runtime = snapshot.data;
        if (runtime == null) {
          return JmHelperMaterialApp(
            theme: buildMobileLightTheme(),
            darkTheme: buildMobileDarkTheme(),
            home: const _MobileSplashView(),
          );
        }
        return MobileJmApp(
          albumApi: runtime.api,
          library: runtime.library,
          authApi: runtime.api,
          downloadApi: runtime.api,
          searchApi: runtime.api,
          settingsApi: runtime.api,
          searchHistoryStore: runtime.historyStore,
          preferencesController: runtime.preferencesController,
          readingProgressController: runtime.readingProgressController,
          imageHeadersProvider: runtime.api.imageRequestHeaders,
        );
      },
    );
  }
}

class _MobileSplashView extends StatelessWidget {
  const _MobileSplashView();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Icon(
                  Icons.auto_stories_outlined,
                  size: 36,
                  color: scheme.onPrimaryContainer,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'JMDownloader',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 16),
              const LinearProgressIndicator(),
              const SizedBox(height: 10),
              Text(
                '正在初始化本地存储…',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class MobileJmApp extends StatefulWidget {
  const MobileJmApp({
    super.key,
    required this.albumApi,
    required this.authApi,
    required this.downloadApi,
    required this.searchApi,
    required this.settingsApi,
    this.searchHistoryStore,
    this.library,
    this.preferencesController,
    this.readingProgressController,
    this.imageHeadersProvider,
    this.cacheManager,
  });

  final AlbumApi albumApi;
  final AuthApi authApi;
  final DownloadApi downloadApi;
  final SearchApi searchApi;
  final SettingsApi settingsApi;
  final SearchHistoryStore? searchHistoryStore;
  final LocalLibrary? library;
  final MobilePreferencesController? preferencesController;
  final ReadingProgressController? readingProgressController;
  final Map<String, String> Function(String url)? imageHeadersProvider;
  final BaseCacheManager? cacheManager;

  @override
  State<MobileJmApp> createState() => _MobileJmAppState();
}

class _MobileJmAppState extends State<MobileJmApp> {
  late final DownloadController _downloadController;
  late final FavoritesController _favoritesController;
  late final SearchResultsController _searchController;
  late final SettingsController _settingsController;
  late final MobilePreferencesController _preferencesController;
  late final bool _ownsPreferences;
  late final ReadingProgressController _readingProgressController;
  late final bool _ownsProgress;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    _downloadController = DownloadController(api: widget.downloadApi);
    _favoritesController = FavoritesController(api: widget.authApi);
    _searchController = SearchResultsController(
      api: widget.searchApi,
      historyStore: widget.searchHistoryStore,
    );
    _settingsController = SettingsController(api: widget.settingsApi);
    _ownsPreferences = widget.preferencesController == null;
    _preferencesController =
        widget.preferencesController ?? MobilePreferencesController();
    _ownsProgress = widget.readingProgressController == null;
    _readingProgressController =
        widget.readingProgressController ?? ReadingProgressController();

    _downloadController.loadHistory();
    _searchController.loadHistory();
    _settingsController.load();
  }

  @override
  void dispose() {
    _downloadController.dispose();
    _favoritesController.dispose();
    _searchController.dispose();
    _settingsController.dispose();
    if (_ownsPreferences) {
      _preferencesController.dispose();
    }
    if (_ownsProgress) {
      _readingProgressController.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(
      builder: (ColorScheme? lightDynamic, ColorScheme? darkDynamic) {
        return ListenableBuilder(
          listenable: _preferencesController,
          builder: (context, _) {
            final useDynamic = _preferencesController.useDynamicColor;
            final lightTheme = buildMobileLightTheme(
              dynamicScheme: useDynamic ? lightDynamic : null,
            );
            final darkTheme = buildMobileDarkTheme(
              dynamicScheme: useDynamic ? darkDynamic : null,
            );

            final shell = MobileShell(
              albumApi: widget.albumApi,
              library: widget.library,
              downloadController: _downloadController,
              favoritesController: _favoritesController,
              searchController: _searchController,
              settingsController: _settingsController,
              preferencesController: _preferencesController,
              readingProgressController: _readingProgressController,
            );

            final home = Builder(
              builder: (innerContext) {
                final brightness = Theme.of(innerContext).brightness;
                final iconBrightness = brightness == Brightness.dark
                    ? Brightness.light
                    : Brightness.dark;
                return AnnotatedRegion<SystemUiOverlayStyle>(
                  value: SystemUiOverlayStyle(
                    statusBarColor: Colors.transparent,
                    systemNavigationBarColor: Colors.transparent,
                    statusBarIconBrightness: iconBrightness,
                    systemNavigationBarIconBrightness: iconBrightness,
                  ),
                  child: shell,
                );
              },
            );

            return MobileImageConfig(
              headersProvider: widget.imageHeadersProvider,
              cacheManager: widget.cacheManager,
              child: JmHelperMaterialApp(
                theme: lightTheme,
                darkTheme: darkTheme,
                themeMode: _preferencesController.themeMode,
                home: home,
              ),
            );
          },
        );
      },
    );
  }
}
