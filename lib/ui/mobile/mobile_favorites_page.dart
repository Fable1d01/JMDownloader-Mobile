import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../features/favorites/favorites_controller.dart';
import 'widgets/mobile_album_grid.dart';
import 'widgets/mobile_confirm_dialog.dart';
import 'widgets/mobile_status_view.dart';

/// 移动端「收藏」Tab：懒加载登录态、支持 Autofill 的登录卡片、收藏夹筛选与无限滚动网格。
class MobileFavoritesPage extends StatefulWidget {
  const MobileFavoritesPage({
    super.key,
    required this.controller,
    required this.onOpenAlbum,
    this.onQuickDownload,
    this.isActive = true,
  });

  final FavoritesController controller;
  final void Function(String albumId, {String? heroTag}) onOpenAlbum;
  final ValueChanged<String>? onQuickDownload;
  final bool isActive;

  @override
  State<MobileFavoritesPage> createState() => _MobileFavoritesPageState();
}

class _MobileFavoritesPageState extends State<MobileFavoritesPage> {
  @override
  void initState() {
    super.initState();
    _maybeLoadAuth();
  }

  @override
  void didUpdateWidget(covariant MobileFavoritesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _maybeLoadAuth();
    }
  }

  void _maybeLoadAuth() {
    if (widget.isActive && !widget.controller.authLoaded) {
      Future<void>.microtask(() {
        if (mounted && !widget.controller.authLoaded) {
          widget.controller.loadAuthStatus();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        if (!controller.authLoaded) {
          if (!widget.isActive) {
            return const SizedBox.shrink();
          }
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (!controller.auth.loggedIn) {
          return _MobileLoginView(controller: controller);
        }
        return _MobileFavoritesView(
          controller: controller,
          onOpenAlbum: widget.onOpenAlbum,
          onQuickDownload: widget.onQuickDownload,
        );
      },
    );
  }
}

class _MobileLoginView extends StatefulWidget {
  const _MobileLoginView({required this.controller});

  final FavoritesController controller;

  @override
  State<_MobileLoginView> createState() => _MobileLoginViewState();
}

class _MobileLoginViewState extends State<_MobileLoginView> {
  final TextEditingController _userController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _obscurePassword = true;

  @override
  void dispose() {
    _userController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final user = _userController.text.trim();
    final pass = _passwordController.text;
    if (user.isEmpty || pass.isEmpty) {
      return;
    }
    final ok = await widget.controller.login(user, pass);
    if (ok) {
      TextInput.finishAutofillContext();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final controller = widget.controller;

    return Scaffold(
      appBar: AppBar(title: const Text('收藏')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Card.outlined(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: AutofillGroup(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Icon(
                        Icons.favorite_outline,
                        size: 40,
                        color: scheme.primary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '登录禁漫账号查看收藏',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '密码只用于本次登录，不会保存在本地。',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 20),
                      TextField(
                        controller: _userController,
                        autofillHints: const [AutofillHints.username],
                        decoration: const InputDecoration(
                          labelText: '用户名',
                          prefixIcon: Icon(Icons.person_outline),
                          border: OutlineInputBorder(),
                        ),
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _passwordController,
                        obscureText: _obscurePassword,
                        autofillHints: const [AutofillHints.password],
                        decoration: InputDecoration(
                          labelText: '密码',
                          prefixIcon: const Icon(Icons.lock_outline),
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                            onPressed: () => setState(
                              () => _obscurePassword = !_obscurePassword,
                            ),
                          ),
                        ),
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _submit(),
                      ),
                      if (controller.loginError.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: scheme.errorContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            controller.loginError,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onErrorContainer,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      FilledButton.icon(
                        onPressed: controller.loggingIn ? null : _submit,
                        icon: controller.loggingIn
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.login),
                        label: const Text('登录'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileFavoritesView extends StatelessWidget {
  const _MobileFavoritesView({
    required this.controller,
    required this.onOpenAlbum,
    this.onQuickDownload,
  });

  final FavoritesController controller;
  final void Function(String albumId, {String? heroTag}) onOpenAlbum;
  final ValueChanged<String>? onQuickDownload;

  Future<void> _confirmLogout(BuildContext context) async {
    final confirmed = await showMobileConfirmDialog(
      context,
      title: '退出登录',
      content: '退出后将清除本地登录凭证，需要重新登录才能查看收藏。',
      confirmLabel: '退出',
      destructive: true,
    );
    if (confirmed) {
      await controller.logout();
    }
  }

  @override
  Widget build(BuildContext context) {
    final folders = controller.page?.folders ?? const [];
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text('${controller.auth.username} 的收藏'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: () => controller.loadFavorites(page: 1),
            icon: const Icon(Icons.refresh),
          ),
          IconButton(
            tooltip: '退出登录',
            onPressed:
                controller.loggingOut ? null : () => _confirmLogout(context),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (controller.logoutError.isNotEmpty)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                controller.logoutError,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          if (folders.length > 1)
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: folders.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final folder = folders[index];
                  return FilterChip(
                    label: Text(folder.name.isEmpty ? '全部' : folder.name),
                    selected: folder.folderId == controller.folderId,
                    onSelected: (_) =>
                        controller.selectFolder(folder.folderId),
                  );
                },
              ),
            ),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    switch (controller.status) {
      case FavoritesStatus.idle:
      case FavoritesStatus.loading:
        return const Center(child: CircularProgressIndicator());
      case FavoritesStatus.failed:
        return MobileStatusView(
          icon: Icons.error_outline,
          message: controller.errorMessage,
          isError: true,
          action: controller.errorRetryable
              ? FilledButton.tonal(
                  onPressed: () => controller.loadFavorites(),
                  child: const Text('重试'),
                )
              : null,
        );
      case FavoritesStatus.loaded:
        final page = controller.page!;
        if (page.results.isEmpty) {
          return const MobileStatusView(
            icon: Icons.favorite_border,
            message: '这个收藏夹还是空的',
          );
        }
        return MobileAlbumGrid(
          items: page.results,
          hasMore: controller.hasMore,
          loadingMore: controller.loadingMore,
          loadMoreError: controller.loadMoreError,
          onLoadMore: controller.loadMore,
          onRefresh: () => controller.loadFavorites(page: 1),
          onOpenAlbum: (id) =>
              onOpenAlbum(id, heroTag: 'favorites_cover_$id'),
          onQuickDownload: onQuickDownload,
          heroTagPrefix: 'favorites',
          header: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Text(
              '共 ${page.total} 个收藏 · 已加载 ${page.results.length} 项',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        );
    }
  }
}
