import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../infrastructure/jm_direct/jm_constants.dart';

/// 移动端封面磁盘缓存管理器（7 天过期，最多 500 张，使用 JsonCacheInfoRepository 兼容桌面预览与移动端）。
abstract final class JmCoverCacheManager {
  static const String cacheKey = 'jmCoverCache';

  static final CacheManager instance = CacheManager(
    Config(
      cacheKey,
      stalePeriod: const Duration(days: 7),
      maxNrOfCacheObjects: 500,
      repo: JsonCacheInfoRepository(databaseName: cacheKey),
    ),
  );

  static Future<int> estimateCacheSizeBytes() async {
    try {
      final tempDir = await getTemporaryDirectory();
      final cacheDir = Directory(p.join(tempDir.path, cacheKey));
      if (!await cacheDir.exists()) {
        return 0;
      }
      var total = 0;
      await for (final entity in cacheDir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          total += await entity.length();
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> clearCache() async {
    try {
      await instance.emptyCache();
    } catch (_) {
      // 忽略测试环境或缓存目录不存在时的异常。
    }
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) {
      return '0 B';
    }
    const kb = 1024;
    const mb = kb * 1024;
    if (bytes < kb) {
      return '$bytes B';
    }
    if (bytes < mb) {
      return '${(bytes / kb).toStringAsFixed(1)} KB';
    }
    return '${(bytes / mb).toStringAsFixed(1)} MB';
  }
}

/// 通过 InheritedWidget 向整棵路由树（含压栈详情页与底部弹窗）注入图片请求头与缓存管理器。
class MobileImageConfig extends InheritedWidget {
  const MobileImageConfig({
    super.key,
    this.headersProvider,
    this.cacheManager,
    required super.child,
  });

  final Map<String, String> Function(String url)? headersProvider;
  final BaseCacheManager? cacheManager;

  static MobileImageConfig? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<MobileImageConfig>();
  }

  @override
  bool updateShouldNotify(MobileImageConfig oldWidget) {
    return headersProvider != oldWidget.headersProvider ||
        cacheManager != oldWidget.cacheManager;
  }
}

/// 移动端统一网络封面组件：带请求头/Cookie 注入、磁盘缓存、按控件宽度降采样、Hero 与 Semantics。
class JmNetworkImage extends StatelessWidget {
  const JmNetworkImage({
    super.key,
    required this.url,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.borderRadius,
    this.memCacheWidth,
    this.memCacheHeight,
    this.semanticLabel,
    this.heroTag,
    this.placeholderIcon = Icons.image_outlined,
  });

  final String url;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final int? memCacheWidth;
  final int? memCacheHeight;
  final String? semanticLabel;
  final Object? heroTag;
  final IconData placeholderIcon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final config = MobileImageConfig.maybeOf(context);
    final trimmedUrl = url.trim();

    Widget buildPlaceholder(IconData icon) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [scheme.primaryContainer, scheme.surfaceContainerHigh],
          ),
        ),
        alignment: Alignment.center,
        child: Icon(
          icon,
          color: scheme.onPrimaryContainer.withValues(alpha: 0.65),
        ),
      );
    }

    Widget content;
    if (trimmedUrl.isEmpty) {
      content = buildPlaceholder(placeholderIcon);
    } else {
      final headers =
          config?.headersProvider?.call(trimmedUrl) ??
          JmConstants.imageHeaders(JmConstants.authDomain);
      content = LayoutBuilder(
        builder: (context, constraints) {
          final resolvedWidth =
              memCacheWidth ??
              (constraints.maxWidth.isFinite && constraints.maxWidth > 0
                  ? (constraints.maxWidth * dpr).round().clamp(1, 1024)
                  : (width != null && width!.isFinite
                        ? (width! * dpr).round().clamp(1, 1024)
                        : null));
          return CachedNetworkImage(
            imageUrl: trimmedUrl,
            cacheManager: config?.cacheManager ?? JmCoverCacheManager.instance,
            httpHeaders: headers,
            width: width,
            height: height,
            fit: fit,
            memCacheWidth: resolvedWidth,
            memCacheHeight: memCacheHeight,
            fadeInDuration: const Duration(milliseconds: 150),
            fadeOutDuration: const Duration(milliseconds: 100),
            placeholder: (_, _) => buildPlaceholder(placeholderIcon),
            errorWidget: (_, _, _) =>
                buildPlaceholder(Icons.broken_image_outlined),
          );
        },
      );
    }

    if (borderRadius != null) {
      content = ClipRRect(borderRadius: borderRadius!, child: content);
    }
    if (semanticLabel != null && semanticLabel!.isNotEmpty) {
      content = Semantics(image: true, label: semanticLabel, child: content);
    }
    if (heroTag != null) {
      content = Hero(tag: heroTag!, child: content);
    }
    return content;
  }
}
