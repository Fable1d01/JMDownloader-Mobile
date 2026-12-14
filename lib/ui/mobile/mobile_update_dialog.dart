import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../infrastructure/github_app_update.dart';

Future<void> showAppUpdateDialog(BuildContext context) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => const MobileUpdateDialog(),
);

enum _Phase {
  checking,
  current,
  available,
  downloading,
  verifying,
  permission,
  opened,
  failed,
}

class MobileUpdateDialog extends StatefulWidget {
  const MobileUpdateDialog({super.key, this.updater});
  final GithubAppUpdate? updater;

  @override
  State<MobileUpdateDialog> createState() => _MobileUpdateDialogState();
}

class _MobileUpdateDialogState extends State<MobileUpdateDialog> {
  late final _updater = widget.updater ?? GithubAppUpdate();
  CancelToken _token = CancelToken();
  AppRelease? _release;
  _Phase _phase = _Phase.checking;
  String _message = '';
  int _received = 0;
  bool _downloaded = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void dispose() {
    _token.cancel();
    _updater.close();
    super.dispose();
  }

  void _fail(Object error) {
    if (!mounted) return;
    if (_token.isCancelled) {
      setState(() => _phase = _Phase.available);
      return;
    }
    setState(() {
      if (error is UpdateFailure ||
          error is FileSystemException ||
          (error is PlatformException && error.code == 'invalid')) {
        _downloaded = false;
      }
      _phase = _Phase.failed;
      _message = switch (error) {
        UpdateFailure e => e.message,
        PlatformException e => e.message ?? '请检查安装权限后重试。',
        FileSystemException _ => '无法读写安装包，请检查可用空间后重试。',
        DioException e
            when e.response?.statusCode == 429 ||
                e.response?.statusCode == 403 =>
          'GitHub 暂时限制了请求，请稍后重试。',
        DioException e when e.response?.statusCode == 404 =>
          '未找到正式版或安装包，请稍后重试。',
        DioException _ => '无法连接 GitHub，请检查网络后重试。',
        _ => '更新失败，请稍后重试。',
      };
    });
  }

  Future<void> _check() async {
    _token = CancelToken();
    setState(() => _phase = _Phase.checking);
    try {
      final release = await _updater.check(_token);
      if (!mounted) return;
      setState(() {
        _release = release;
        _phase = release.available ? _Phase.available : _Phase.current;
      });
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _download() async {
    _token = CancelToken();
    setState(() {
      _phase = _Phase.downloading;
      _received = 0;
    });
    try {
      final release = _release!;
      await _updater.download(release, _token, (count) {
        if (mounted &&
            count * 100 ~/ release.size != _received * 100 ~/ release.size) {
          setState(() => _received = count);
        }
      });
      if (!mounted) return;
      if (_token.isCancelled) {
        setState(() => _phase = _Phase.available);
        return;
      }
      _downloaded = true;
      await _install();
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _install() async {
    setState(() => _phase = _Phase.verifying);
    try {
      final release = _release!;
      await _updater.verify(release);
      if (!mounted) return;
      final opened = await _updater.install(release);
      if (!mounted) return;
      setState(() => _phase = opened ? _Phase.opened : _Phase.permission);
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _settings() async {
    try {
      await _updater.openPermissionSettings();
    } catch (error) {
      _fail(error);
    }
  }

  String _size(int bytes) => '${(bytes / 1048576).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) {
    final release = _release;
    final theme = Theme.of(context);
    final title = switch (_phase) {
      _Phase.checking => '正在检查更新',
      _Phase.current => '暂无可用更新',
      _Phase.available => '发现新版本',
      _Phase.downloading => '正在下载更新',
      _Phase.verifying => '正在校验安装包',
      _Phase.permission => '需要安装权限',
      _Phase.opened => '已打开系统安装器',
      _Phase.failed => '更新失败',
    };
    final downloading = _phase == _Phase.downloading;
    return PopScope(
      canPop: _phase != _Phase.verifying,
      child: AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_phase == _Phase.checking || _phase == _Phase.verifying)
              const LinearProgressIndicator(),
            if (_phase == _Phase.current && release != null)
              Text(
                release.current == release.version
                    ? '当前已是最新正式版 v${release.current}。'
                    : '本机 v${release.current} 高于 GitHub 正式版 v${release.version}，无需更新。',
              ),
            if (_phase == _Phase.available && release != null) ...[
              Text(
                'v${release.current} → v${release.version}  ·  ${_size(release.size)}',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 12),
              Text(release.notes.isEmpty ? '此版本未提供更新说明。' : release.notes),
            ],
            if (downloading && release != null) ...[
              LinearProgressIndicator(value: _received / release.size),
              const SizedBox(height: 12),
              Text(
                '${_size(_received)} / ${_size(release.size)}  ·  ${_received * 100 ~/ release.size}%',
              ),
            ],
            if (_phase == _Phase.permission)
              const Text('请在系统设置中允许 JMDownloader 安装应用，返回后点「继续安装」。'),
            if (_phase == _Phase.opened)
              const Text('请在系统界面确认更新。若已取消，可重新打开安装器。'),
            if (_phase == _Phase.failed) Text(_message),
          ],
        ),
        actions: [
          if (downloading)
            TextButton(
              onPressed: () => _token.cancel(),
              child: const Text('取消下载'),
            )
          else if (_phase != _Phase.verifying)
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(_phase == _Phase.available ? '稍后再说' : '关闭'),
            ),
          if (_phase == _Phase.available)
            FilledButton(onPressed: _download, child: const Text('下载并安装')),
          if (_phase == _Phase.permission)
            TextButton(onPressed: _settings, child: const Text('去设置')),
          if (_phase == _Phase.permission || _phase == _Phase.opened)
            FilledButton(onPressed: _install, child: const Text('继续安装')),
          if (_phase == _Phase.failed)
            FilledButton(
              onPressed: release == null
                  ? _check
                  : _downloaded
                  ? _install
                  : _download,
              child: const Text('重试'),
            ),
        ],
      ),
    );
  }
}
