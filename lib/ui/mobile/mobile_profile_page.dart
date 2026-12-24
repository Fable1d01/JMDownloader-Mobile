import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../features/favorites/favorites_controller.dart';
import '../../features/settings/settings_controller.dart';
import '../../infrastructure/jm_direct/jm_direct_store.dart';
import 'mobile_preferences.dart';
import 'mobile_update_dialog.dart';
import 'widgets/jm_network_image.dart';
import 'widgets/mobile_confirm_dialog.dart';

/// 移动端「我的」Tab：账号状态、即时防抖保存下载参数、阅读与发现偏好、缓存管理与动态版本信息。
class MobileProfilePage extends StatefulWidget {
  const MobileProfilePage({
    super.key,
    required this.favoritesController,
    required this.settingsController,
    required this.preferencesController,
    required this.onGoToLogin,
    this.isActive = true,
    this.defaultRoot = '',
  });

  final FavoritesController favoritesController;
  final SettingsController settingsController;
  final MobilePreferencesController preferencesController;
  final VoidCallback onGoToLogin;
  final bool isActive;
  final String defaultRoot;

  @override
  State<MobileProfilePage> createState() => _MobileProfilePageState();
}

class _MobileProfilePageState extends State<MobileProfilePage> {
  String _downloadDir = '';
  String _format = 'images';
  String _imageFormat = 'jpg';
  bool _defaultMerge = false;
  int _maxConcurrent = 2;
  String _syncedFrom = '';

  Timer? _saveDebounce;
  bool _hasPendingSave = false;
  bool _justSaved = false;

  String _appVersion = '1.0.8';
  int? _cacheBytes;
  bool _clearingCache = false;

  static const int _minConcurrent = 1;
  static const int _maxConcurrentLimit = 5;

  @override
  void initState() {
    super.initState();
    widget.settingsController.addListener(_onSettingsChanged);
    _maybeLoadOrSync();
    unawaited(_loadMeta());
  }

  @override
  void didUpdateWidget(covariant MobileProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _maybeLoadOrSync();
      unawaited(_refreshCacheSize());
    }
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    if (_hasPendingSave) {
      _hasPendingSave = false;
      unawaited(
        widget.settingsController.save(
          downloadDir: _downloadDir,
          defaultOutputFormat: _format,
          maxConcurrentDownloads: _maxConcurrent,
          imageThreads: defaultMobileSettings.imageThreads,
          imageFormat: _imageFormat,
          defaultMerge: _defaultMerge,
        ),
      );
    }
    widget.settingsController.removeListener(_onSettingsChanged);
    super.dispose();
  }

  Future<void> _loadMeta() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted && info.version.isNotEmpty) {
        setState(() => _appVersion = info.version);
      }
    } catch (_) {
      // 测试环境保留默认版本号。
    }
    await _refreshCacheSize();
  }

  Future<void> _refreshCacheSize() async {
    final bytes = await JmCoverCacheManager.estimateCacheSizeBytes();
    if (mounted) {
      setState(() => _cacheBytes = bytes);
    }
  }

  void _maybeLoadOrSync() {
    if (widget.isActive && !widget.favoritesController.authLoaded) {
      Future<void>.microtask(() async {
        if (mounted && widget.isActive) {
          await widget.favoritesController.loadAuthStatus(withFavorites: false);
        }
      });
    }
    if (widget.settingsController.status == SettingsStatus.idle) {
      if (widget.isActive) {
        Future<void>.microtask(() {
          if (mounted &&
              widget.settingsController.status == SettingsStatus.idle) {
            widget.settingsController.load();
          }
        });
      }
    } else {
      _syncFromSettings();
    }
  }

  void _onSettingsChanged() {
    if (!_hasPendingSave) {
      _syncFromSettings();
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _syncFromSettings() {
    final settings = widget.settingsController.settings;
    if (settings == null) {
      return;
    }
    final marker =
        '${settings.downloadDir}|${settings.defaultOutputFormat}'
        '|${settings.maxConcurrentDownloads}'
        '|${settings.imageFormat}|${settings.defaultMerge}';
    if (marker == _syncedFrom) {
      return;
    }
    _syncedFrom = marker;
    _downloadDir = settings.downloadDir;
    _format = settings.defaultOutputFormat;
    _imageFormat = settings.imageFormat;
    _defaultMerge = settings.defaultMerge;
    _maxConcurrent = settings.maxConcurrentDownloads.clamp(
      _minConcurrent,
      _maxConcurrentLimit,
    );
  }

  void _scheduleAutoSave({bool immediate = false}) {
    _hasPendingSave = true;
    _justSaved = false;
    _saveDebounce?.cancel();
    if (immediate) {
      unawaited(_flushSave());
    } else {
      _saveDebounce = Timer(const Duration(milliseconds: 350), () {
        unawaited(_flushSave());
      });
    }
  }

  Future<void> _flushSave() async {
    _saveDebounce?.cancel();
    _saveDebounce = null;
    if (!_hasPendingSave) {
      return;
    }
    _hasPendingSave = false;

    final prev = widget.settingsController.settings;
    final ok = await widget.settingsController.save(
      downloadDir: _downloadDir,
      defaultOutputFormat: _format,
      maxConcurrentDownloads: _maxConcurrent,
      imageThreads: defaultMobileSettings.imageThreads,
      imageFormat: _imageFormat,
      defaultMerge: _defaultMerge,
    );
    if (!mounted) {
      return;
    }
    if (ok) {
      setState(() => _justSaved = true);
    } else {
      if (prev != null) {
        _syncedFrom = '';
        _syncFromSettings();
      }
      setState(() => _justSaved = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('保存失败：${widget.settingsController.errorMessage}'),
        ),
      );
    }
  }

  Future<void> _editDownloadDir() async {
    final controller = TextEditingController(text: _downloadDir);
    final messenger = ScaffoldMessenger.of(context);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('设置保存目录'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: controller,
              decoration: const InputDecoration(hintText: '留空则使用应用默认目录'),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () async {
                try {
                  final picked = await FilePicker.platform.getDirectoryPath(
                    dialogTitle: '选择下载目录',
                  );
                  if (picked != null && picked.isNotEmpty) {
                    controller.text = picked;
                  }
                } on MissingPluginException {
                  messenger.showSnackBar(
                    const SnackBar(content: Text('当前环境不支持目录选择器，请手动输入路径')),
                  );
                } catch (error) {
                  messenger.showSnackBar(
                    SnackBar(content: Text('选择目录失败：$error')),
                  );
                }
              },
              icon: const Icon(Icons.folder_open_outlined),
              label: const Text('浏览目录'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null && mounted && result != _downloadDir) {
      setState(() => _downloadDir = result);
      _scheduleAutoSave(immediate: true);
    }
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showMobileConfirmDialog(
      context,
      title: '退出登录',
      content: '退出后将清除本地登录凭证，需要重新登录才能查看收藏。',
      confirmLabel: '退出',
      destructive: true,
    );
    if (confirmed) {
      await widget.favoritesController.logout();
    }
  }

  Future<void> _confirmClearImageCache() async {
    final confirmed = await showMobileConfirmDialog(
      context,
      title: '清除图片缓存',
      content: '将清空磁盘和内存中的网络封面缓存，已下载到本地的漫画不受影响。',
      confirmLabel: '清除',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _clearingCache = true);
    await JmCoverCacheManager.clearCache();
    await _refreshCacheSize();
    if (mounted) {
      setState(() => _clearingCache = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已清除封面缓存')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('我的')),
      body: ListenableBuilder(
        listenable: Listenable.merge([
          widget.favoritesController,
          widget.settingsController,
          widget.preferencesController,
        ]),
        builder: (context, _) {
          final auth = widget.favoritesController.auth;
          final settingsCtrl = widget.settingsController;
          final prefs = widget.preferencesController;
          final theme = Theme.of(context);
          final scheme = theme.colorScheme;

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
            children: [
              const _SectionHeader('账号'),
              _SettingsGroup(
                children: [
                  ListTile(
                    leading: CircleAvatar(
                      child: Icon(
                        auth.loggedIn ? Icons.person : Icons.person_outline,
                      ),
                    ),
                    title: Text(!widget.favoritesController.authLoaded
                        ? '正在读取账号…'
                        : auth.loggedIn ? auth.username : '未登录'),
                    subtitle: Text(
                      widget.favoritesController.logoutError.isNotEmpty
                          ? widget.favoritesController.logoutError
                          : auth.loggedIn
                          ? '已登录禁漫账号'
                          : '登录后同步收藏',
                      style: widget.favoritesController.logoutError.isNotEmpty
                          ? TextStyle(color: scheme.error)
                          : null,
                    ),
                    trailing: auth.loggedIn
                        ? TextButton(
                            onPressed: widget.favoritesController.loggingOut
                                ? null
                                : _confirmLogout,
                            child: const Text('退出登录'),
                          )
                        : FilledButton.tonal(
                            onPressed: widget.favoritesController.authLoaded ? widget.onGoToLogin : null,
                            child: const Text('去登录'),
                          ),
                  ),
                ],
              ),
              _SectionHeader(
                '下载设置',
                trailing: settingsCtrl.saving
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : _justSaved
                    ? Text(
                        '已自动保存',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.primary,
                        ),
                      )
                    : null,
              ),
              _SettingsGroup(
                children: [
                  if (settingsCtrl.status == SettingsStatus.idle &&
                      !widget.isActive)
                    const SizedBox.shrink()
                  else if (settingsCtrl.status == SettingsStatus.loading &&
                      settingsCtrl.settings == null)
                    const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (settingsCtrl.status == SettingsStatus.failed)
                    ListTile(
                      leading: const Icon(Icons.error_outline),
                      title: const Text('下载设置读取失败'),
                      subtitle: Text(settingsCtrl.errorMessage),
                      trailing: TextButton(onPressed: settingsCtrl.load, child: const Text('重试')),
                    )
                  else ...[
                    ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: const Text('保存位置'),
                      subtitle: Text(
                        _downloadDir.isEmpty
                            ? (widget.defaultRoot.isEmpty ? '应用默认目录' : widget.defaultRoot)
                            : _downloadDir,
                      ),
                      trailing: const Icon(Icons.edit_outlined),
                      onTap: _editDownloadDir,
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('默认输出格式', style: theme.textTheme.titleSmall),
                          const SizedBox(height: 8),
                          SegmentedButton<String>(
                            showSelectedIcon: false,
                            expandedInsets: EdgeInsets.zero,
                            segments: const [
                              ButtonSegment(value: 'images', label: Text('图片')),
                              ButtonSegment(value: 'pdf', label: Text('PDF')),
                              ButtonSegment(value: 'zip', label: Text('ZIP')),
                            ],
                            selected: {_format},
                            onSelectionChanged: (s) {
                              setState(() => _format = s.first);
                              _scheduleAutoSave();
                            },
                          ),
                          const SizedBox(height: 16),
                          Text('图片转码格式', style: theme.textTheme.titleSmall),
                          const SizedBox(height: 4),
                          Text(
                            'JPG 占用空间小，打包快。PNG 无损，文件较大。',
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: 8),
                          SegmentedButton<String>(
                            showSelectedIcon: false,
                            expandedInsets: EdgeInsets.zero,
                            segments: const [
                              ButtonSegment(value: 'png', label: Text('PNG')),
                              ButtonSegment(value: 'jpg', label: Text('JPG')),
                              ButtonSegment(value: 'webp', label: Text('webp')),
                            ],
                            selected: {_imageFormat},
                            onSelectionChanged: (s) {
                              setState(() => _imageFormat = s.first);
                              _scheduleAutoSave();
                            },
                          ),
                        ],
                      ),
                    ),
                    SwitchListTile(
                      title: const Text('PDF / ZIP 合并为单个文件'),
                      subtitle: const Text('关闭时按章节分别输出文件'),
                      value: _defaultMerge,
                      onChanged: (v) {
                        setState(() => _defaultMerge = v);
                        _scheduleAutoSave();
                      },
                    ),
                    ListTile(
                      title: Text('同时下载任务数：$_maxConcurrent'),
                      subtitle: Slider(
                        value: _maxConcurrent.toDouble(),
                        min: _minConcurrent.toDouble(),
                        max: _maxConcurrentLimit.toDouble(),
                        divisions: _maxConcurrentLimit - _minConcurrent,
                        label: '$_maxConcurrent',
                        onChanged: (v) =>
                            setState(() => _maxConcurrent = v.round()),
                        onChangeEnd: (_) => _scheduleAutoSave(immediate: true),
                      ),
                    ),
                  ],
                ],
              ),
              const _SectionHeader('阅读与发现'),
              _SettingsGroup(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('默认阅读模式', style: theme.textTheme.titleSmall),
                        const SizedBox(height: 8),
                        SegmentedButton<ReaderMode>(
                          showSelectedIcon: false,
                          expandedInsets: EdgeInsets.zero,
                          segments: [
                            for (final mode in ReaderMode.values)
                              ButtonSegment(
                                value: mode,
                                label: Text(mode.label),
                              ),
                          ],
                          selected: {prefs.readerMode},
                          onSelectionChanged: (s) =>
                              prefs.setReaderMode(s.first),
                        ),
                      ],
                    ),
                  ),
                  SwitchListTile(
                    title: const Text('剪贴板识别 JM 号'),
                    subtitle: const Text('回到发现页时自动检测复制的 JM 号'),
                    value: prefs.clipboardDetectEnabled,
                    onChanged: prefs.setClipboardDetectEnabled,
                  ),
                ],
              ),
              const _SectionHeader('外观'),
              _SettingsGroup(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('主题模式', style: theme.textTheme.titleSmall),
                        const SizedBox(height: 8),
                        SegmentedButton<ThemeMode>(
                          showSelectedIcon: false,
                          expandedInsets: EdgeInsets.zero,
                          segments: const [
                            ButtonSegment(
                              value: ThemeMode.system,
                              label: Text('跟随系统'),
                            ),
                            ButtonSegment(
                              value: ThemeMode.light,
                              label: Text('浅色'),
                            ),
                            ButtonSegment(
                              value: ThemeMode.dark,
                              label: Text('深色'),
                            ),
                          ],
                          selected: {prefs.themeMode},
                          onSelectionChanged: (s) =>
                              prefs.setThemeMode(s.first),
                        ),
                      ],
                    ),
                  ),
                  SwitchListTile(
                    title: const Text('系统动态取色'),
                    subtitle: const Text('Android 12 及以上可跟随壁纸取色'),
                    value: prefs.useDynamicColor,
                    onChanged: prefs.setUseDynamicColor,
                  ),
                ],
              ),
              const _SectionHeader('存储与缓存'),
              _SettingsGroup(
                children: [
                  ListTile(
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: const Text('图片磁盘缓存'),
                    subtitle: Text(
                      _cacheBytes == null
                          ? '正在统计...'
                          : JmCoverCacheManager.formatBytes(_cacheBytes!),
                    ),
                    trailing: TextButton(
                      onPressed: _clearingCache
                          ? null
                          : _confirmClearImageCache,
                      child: const Text('清除'),
                    ),
                  ),
                ],
              ),
              const _SectionHeader('关于'),
              _SettingsGroup(
                children: [
                  ListTile(
                    leading: Icon(
                      Icons.auto_stories_rounded,
                      color: scheme.primary,
                    ),
                    title: const Text('JMDownloader'),
                    subtitle: Text('Android v$_appVersion'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.system_update_rounded),
                    title: const Text('检查更新'),
                    subtitle: const Text('从 GitHub 获取最新正式版'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => showAppUpdateDialog(context),
                  ),
                  ListTile(
                    leading: const Icon(Icons.description_outlined),
                    title: const Text('开源许可'),
                    onTap: () => showLicensePage(
                      context: context,
                      applicationName: 'JMDownloader',
                      applicationVersion: _appVersion,
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.title, {this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 9),
      child: Row(
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          if (trailing != null) ...[const Spacer(), trailing!],
        ],
      ),
    );
  }
}
