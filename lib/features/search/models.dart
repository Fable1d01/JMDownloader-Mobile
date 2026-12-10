/// 将搜索限定到单个字段。对应 worker 的 `type` 查询参数，
/// 以及 jmcomic 的分类型搜索方法。
enum SearchType {
  site('site', '综合'),
  work('work', '作品名'),
  author('author', '作者'),
  tag('tag', '标签');

  const SearchType(this.wire, this.label);

  /// 发送给 worker `/search?type=` 参数的值。
  final String wire;

  /// 在筛选控件中展示的、面向用户的标签文案。
  final String label;

  static SearchType fromWire(String? wire) {
    for (final value in SearchType.values) {
      if (value.wire == wire) {
        return value;
      }
    }
    return SearchType.site;
  }
}

class SearchHistoryEntry {
  const SearchHistoryEntry({
    required this.query,
    required this.type,
    required this.searchedAt,
    this.isAlbumId = false,
  });

  final String query;
  final SearchType type;
  final DateTime searchedAt;
  final bool isAlbumId;

  String get displayQuery => isAlbumId ? 'JM$query' : query;

  String get typeLabel => isAlbumId ? 'JM号' : type.label;

  String get compactLabel {
    if (isAlbumId) {
      return 'JM$query';
    }
    return type == SearchType.site ? query : '${type.label} · $query';
  }

  bool matchesKey(SearchHistoryEntry other) =>
      isAlbumId == other.isAlbumId &&
      type == other.type &&
      query == other.query;

  Map<String, Object?> toJson() => <String, Object?>{
        'query': query,
        'type': type.wire,
        'is_album_id': isAlbumId,
        'searched_at': searchedAt.toIso8601String(),
      };

  static SearchHistoryEntry? tryFromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final query = raw['query'];
    if (query is! String || query.trim().isEmpty) {
      return null;
    }
    final typeWire = raw['type'] as String?;
    final isAlbumId = raw['is_album_id'] as bool? ?? false;
    final rawTime = raw['searched_at'];
    final searchedAt = rawTime is String
        ? (DateTime.tryParse(rawTime) ??
            DateTime.fromMillisecondsSinceEpoch(0))
        : DateTime.fromMillisecondsSinceEpoch(0);
    return SearchHistoryEntry(
      query: query.trim(),
      type: SearchType.fromWire(typeWire),
      searchedAt: searchedAt,
      isAlbumId: isAlbumId,
    );
  }
}

String formatSearchHistoryTime(DateTime time, {DateTime? now}) {
  final local = time.toLocal();
  final current = (now ?? DateTime.now()).toLocal();
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  final hhmm = '$hh:$mm';

  final localDate = DateTime(local.year, local.month, local.day);
  final currentDate = DateTime(current.year, current.month, current.day);
  final dayDiff = currentDate.difference(localDate).inDays;

  if (dayDiff == 0) {
    return '今天 $hhmm';
  }
  if (dayDiff == 1) {
    return '昨天 $hhmm';
  }
  final month = local.month.toString().padLeft(2, '0');
  final day = local.day.toString().padLeft(2, '0');
  if (local.year == current.year) {
    return '$month-$day $hhmm';
  }
  return '${local.year}-$month-$day $hhmm';
}

class SearchResultItem {
  const SearchResultItem({
    required this.albumId,
    required this.title,
    required this.coverUrl,
    required this.tags,
  });

  final String albumId;
  final String title;
  final String coverUrl;
  final List<String> tags;

  factory SearchResultItem.fromJson(Map<String, Object?> json) {
    return SearchResultItem(
      albumId: json['album_id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      coverUrl: json['cover_url'] as String? ?? '',
      tags: (json['tags'] as List<Object?>? ?? const []).cast<String>(),
    );
  }
}

class SearchResultPage {
  const SearchResultPage({
    required this.query,
    required this.page,
    required this.total,
    required this.pageCount,
    required this.results,
  });

  final String query;
  final int page;
  final int total;
  final int pageCount;
  final List<SearchResultItem> results;

  factory SearchResultPage.fromJson(Map<String, Object?> json) {
    final results = json['results'] as List<Object?>? ?? const [];
    return SearchResultPage(
      query: json['query'] as String? ?? '',
      page: json['page'] as int? ?? 1,
      total: json['total'] as int? ?? 0,
      pageCount: json['page_count'] as int? ?? 1,
      results: results
          .cast<Map<String, Object?>>()
          .map(SearchResultItem.fromJson)
          .toList(growable: false),
    );
  }
}
