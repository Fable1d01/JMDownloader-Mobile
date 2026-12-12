import 'package:flutter/material.dart';

import '../../features/album_detail/models.dart';
import '../theme/tokens.dart';

/// 下载任务状态在队列与历史页中的统一视觉映射。
class DownloadStatusView {
  const DownloadStatusView({
    required this.label,
    required this.icon,
    required this.color,
    required this.formatLabel,
  });

  final String label;
  final IconData icon;
  final Color color;
  final String formatLabel;

  static DownloadStatusView of(DownloadTask task) {
    final progress = task.total > 0 ? '${task.downloaded}/${task.total}' : '';
    final format = formatLabelOf(task.outputFormat);
    switch (task.status) {
      case 'queued':
        return DownloadStatusView(
          label: '排队中',
          icon: Icons.schedule_outlined,
          color: JmColors.tone,
          formatLabel: format,
        );
      case 'running':
        return DownloadStatusView(
          label: '下载中 · ${progress.isEmpty ? '准备中' : progress}',
          icon: Icons.downloading_outlined,
          color: JmColors.riso,
          formatLabel: format,
        );
      case 'packaging':
        return DownloadStatusView(
          label: '打包中${progress.isEmpty ? '' : ' · $progress'}',
          icon: Icons.inventory_2_outlined,
          color: JmColors.riso,
          formatLabel: format,
        );
      case 'completed':
        return DownloadStatusView(
          label: '已完成${progress.isEmpty ? '' : ' · $progress'}',
          icon: Icons.check_circle_outline,
          color: JmColors.sumi,
          formatLabel: format,
        );
      case 'cancel_pending':
        return DownloadStatusView(
          label: '已停止 · 取消待保存',
          icon: Icons.warning_amber_rounded,
          color: JmColors.alert,
          formatLabel: format,
        );
      case 'cancelled':
        return DownloadStatusView(
          label: '已取消${progress.isEmpty ? '' : ' · $progress'}',
          icon: Icons.cancel_outlined,
          color: JmColors.tone,
          formatLabel: format,
        );
      case 'failed':
        return DownloadStatusView(
          label: '失败',
          icon: Icons.error_outline,
          color: JmColors.alert,
          formatLabel: format,
        );
      default:
        return DownloadStatusView(
          label: task.status,
          icon: Icons.help_outline,
          color: JmColors.tone,
          formatLabel: format,
        );
    }
  }

  static String formatLabelOf(String format) {
    switch (format) {
      case 'pdf':
        return 'PDF';
      case 'zip':
        return 'ZIP';
      default:
        return '图片';
    }
  }

  static String taskDisplayTitle(DownloadTask task) {
    final label = task.title.isEmpty ? 'JM${task.albumId}' : task.title;
    final scope = task.photoIds.isEmpty ? '（全本）' : '（${task.photoIds.length} 章）';
    return '$label$scope';
  }
}
