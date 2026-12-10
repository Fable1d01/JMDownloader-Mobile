import 'package:flutter/foundation.dart';

import '../../app/error_text.dart';
import 'models.dart';

abstract class AlbumApi {
  Future<AlbumDetail> getAlbumDetail(String albumId);
}

enum AlbumDetailStatus {
  idle,
  loading,
  loaded,
  failed,
}

class AlbumDetailController extends ChangeNotifier {
  AlbumDetailController({required AlbumApi api}) : _api = api;

  final AlbumApi _api;

  AlbumDetailStatus status = AlbumDetailStatus.idle;
  AlbumDetail? album;
  String errorMessage = '';
  bool errorRetryable = true;
  String _lastInput = '';
  int _requestSeq = 0;

  Future<void> fetch(String input) async {
    _lastInput = input;
    final id = _extractId(input);
    if (id.isEmpty) {
      status = AlbumDetailStatus.failed;
      album = null;
      errorMessage = '请输入有效的 JM ID';
      errorRetryable = false;
      notifyListeners();
      return;
    }

    final seq = ++_requestSeq;
    status = AlbumDetailStatus.loading;
    album = null;
    errorMessage = '';
    errorRetryable = true;
    notifyListeners();

    try {
      final fetched = await _api.getAlbumDetail(id);
      if (seq != _requestSeq) {
        return;
      }
      album = fetched;
      status = AlbumDetailStatus.loaded;
    } catch (error) {
      if (seq != _requestSeq) {
        return;
      }
      status = AlbumDetailStatus.failed;
      errorMessage = describeError(error);
      errorRetryable = isRetryableError(error);
    }
    notifyListeners();
  }

  /// 使用最近一次请求的输入重新拉取本子详情。
  Future<void> retry() async {
    if (_lastInput.isEmpty) {
      return;
    }
    await fetch(_lastInput);
  }

  String _extractId(String input) {
    return RegExp(r'\d+')
        .allMatches(input)
        .map((match) => match.group(0) ?? '')
        .join();
  }
}
