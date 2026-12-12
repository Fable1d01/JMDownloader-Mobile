import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../app/error_text.dart';
import 'models.dart';
import 'search_history_store.dart';

export 'models.dart' show SearchType;

typedef _HistoryKey = ({String query, SearchType type, bool isAlbumId});

abstract class SearchApi {
  Future<SearchResultPage> search(
    String query, {
    int page,
    SearchType type,
  });
}

enum SearchStatus {
  idle,
  loading,
  loaded,
  failed,
}

class SearchResultsController extends ChangeNotifier {
  SearchResultsController({
    required SearchApi api,
    SearchHistoryStore? historyStore,
    DateTime Function()? clock,
  })  : _api = api,
        _historyStore = historyStore ?? MemorySearchHistoryStore(),
        _clock = clock ?? DateTime.now;

  static const int maxHistoryItems = 50;

  final SearchApi _api;
  final SearchHistoryStore _historyStore;
  final DateTime Function() _clock;

  SearchStatus status = SearchStatus.idle;
  SearchResultPage? page;
  String errorMessage = '';
  bool errorRetryable = true;
  bool loadingMore = false;
  String loadMoreError = '';
  String _lastQuery = '';
  SearchType _lastType = SearchType.site;
  int _requestSeq = 0;

  final List<SearchHistoryEntry> _history = <SearchHistoryEntry>[];
  bool _historyLoaded = false;
  bool _historyClearedBeforeLoad = false;
  final Set<_HistoryKey> _removedBeforeLoad = <_HistoryKey>{};

  String get lastQuery => _lastQuery;
  SearchType get lastType => _lastType;
  bool get hasMore => page != null && page!.page < page!.pageCount;
  List<SearchHistoryEntry> get history =>
      List<SearchHistoryEntry>.unmodifiable(_history);

  _HistoryKey _keyFor(SearchHistoryEntry entry) => (
        query: entry.query,
        type: entry.type,
        isAlbumId: entry.isAlbumId,
      );

  Future<void> loadHistory() async {
    List<SearchHistoryEntry> loaded = const [];
    try {
      loaded = await _historyStore.load();
    } catch (_) {
      loaded = const [];
    }

    _historyLoaded = true;
    final hadMutationsBeforeLoad = _history.isNotEmpty ||
        _historyClearedBeforeLoad ||
        _removedBeforeLoad.isNotEmpty;

    if (!_historyClearedBeforeLoad) {
      final seenKeys = _history.map(_keyFor).toSet();
      for (final entry in loaded) {
        final key = _keyFor(entry);
        if (_removedBeforeLoad.contains(key)) {
          continue;
        }
        if (seenKeys.add(key)) {
          _history.add(entry);
          if (_history.length >= maxHistoryItems) {
            break;
          }
        }
      }
      if (_history.length > maxHistoryItems) {
        _history.removeRange(maxHistoryItems, _history.length);
      }
    }

    _historyClearedBeforeLoad = false;
    _removedBeforeLoad.clear();
    notifyListeners();

    if (hadMutationsBeforeLoad) {
      await _persistHistory();
    }
  }

  Future<void> _persistHistory() async {
    try {
      await _historyStore.save(List<SearchHistoryEntry>.unmodifiable(_history));
    } catch (_) {
      // 持久化失败不影响搜索流程。
    }
  }

  void _insertHistoryEntry(SearchHistoryEntry entry, {bool notify = true}) {
    _history.removeWhere((existing) => existing.matchesKey(entry));
    _history.insert(0, entry);
    if (_history.length > maxHistoryItems) {
      _history.removeRange(maxHistoryItems, _history.length);
    }
    _removedBeforeLoad.remove(_keyFor(entry));
    _historyClearedBeforeLoad = false;
    if (notify) {
      notifyListeners();
    }
    unawaited(_persistHistory());
  }

  void recordSearch(String query, {SearchType type = SearchType.site}) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return;
    }
    _insertHistoryEntry(
      SearchHistoryEntry(
        query: trimmed,
        type: type,
        searchedAt: _clock(),
      ),
    );
  }

  void recordAlbumLookup(String albumId) {
    final normalized =
        RegExp(r'\d+').allMatches(albumId).map((m) => m.group(0)).join();
    if (normalized.isEmpty) {
      return;
    }
    _insertHistoryEntry(
      SearchHistoryEntry(
        query: normalized,
        type: SearchType.site,
        searchedAt: _clock(),
        isAlbumId: true,
      ),
    );
  }

  Future<void> removeHistoryEntry(SearchHistoryEntry entry) async {
    _history.removeWhere((existing) => existing.matchesKey(entry));
    if (!_historyLoaded) {
      _removedBeforeLoad.add(_keyFor(entry));
    }
    notifyListeners();
    await _persistHistory();
  }

  Future<void> clearHistory() async {
    if (!_historyLoaded) {
      _historyClearedBeforeLoad = true;
      _removedBeforeLoad.clear();
    }
    _history.clear();
    notifyListeners();
    await _persistHistory();
  }

  /// Invalidate both the first page and any in-flight pagination.
  void resetResults() {
    ++_requestSeq;
    status = SearchStatus.idle;
    page = null;
    _lastQuery = '';
    errorMessage = '';
    errorRetryable = true;
    loadingMore = false;
    loadMoreError = '';
    notifyListeners();
  }

  Future<void> search(
    String query, {
    int page = 1,
    SearchType type = SearchType.site,
    bool recordHistory = true,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      status = SearchStatus.failed;
      errorMessage = '请输入搜索关键词';
      errorRetryable = false;
      loadingMore = false;
      loadMoreError = '';
      notifyListeners();
      return;
    }

    if (recordHistory && page == 1) {
      _insertHistoryEntry(
        SearchHistoryEntry(
          query: trimmed,
          type: type,
          searchedAt: _clock(),
        ),
        notify: false,
      );
    }

    final seq = ++_requestSeq;
    _lastQuery = trimmed;
    _lastType = type;
    status = SearchStatus.loading;
    errorMessage = '';
    errorRetryable = true;
    loadingMore = false;
    loadMoreError = '';
    notifyListeners();

    try {
      final result = await _api.search(trimmed, page: page, type: type);
      if (seq != _requestSeq) {
        return;
      }
      this.page = result;
      status = SearchStatus.loaded;
    } catch (error) {
      if (seq != _requestSeq) {
        return;
      }
      status = SearchStatus.failed;
      errorMessage = describeError(error);
      errorRetryable = isRetryableError(error);
    }
    notifyListeners();
  }

  /// 在另一页上重新执行上一次的查询（及类型）；供桌面端分页使用。
  Future<void> goToPage(int page) async {
    if (_lastQuery.isEmpty) {
      return;
    }
    await search(_lastQuery, page: page, type: _lastType, recordHistory: false);
  }

  /// 追加加载下一页并合并到当前结果；供移动端无限滚动使用。
  Future<void> loadMore() async {
    final current = page;
    if (current == null ||
        _lastQuery.isEmpty ||
        loadingMore ||
        status != SearchStatus.loaded ||
        !hasMore) {
      return;
    }

    final seq = _requestSeq;
    loadingMore = true;
    loadMoreError = '';
    notifyListeners();

    try {
      final next = await _api.search(
        _lastQuery,
        page: current.page + 1,
        type: _lastType,
      );
      if (seq != _requestSeq) {
        return;
      }
      final seenIds = current.results.map((e) => e.albumId).toSet();
      final merged = <SearchResultItem>[
        ...current.results,
        for (final item in next.results)
          if (seenIds.add(item.albumId)) item,
      ];
      page = SearchResultPage(
        query: next.query,
        page: next.page,
        total: next.total,
        pageCount: next.pageCount,
        results: merged,
      );
    } catch (error) {
      if (seq != _requestSeq) {
        return;
      }
      loadMoreError = describeError(error);
    } finally {
      if (seq == _requestSeq) {
        loadingMore = false;
        notifyListeners();
      }
    }
  }
}
