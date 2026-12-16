import 'package:flutter/foundation.dart';

class MediaAspectRatioCache {
  MediaAspectRatioCache._();

  static const int maxEntries = 3000;
  static const double _failedSentinel = -1.0;

  static final Map<String, double> _cache = <String, double>{};

  static double? _touch(String url) {
    final value = _cache.remove(url);
    if (value == null) return null;
    _cache[url] = value;
    return value;
  }

  static void _insert(String url, double value) {
    _cache.remove(url);
    _cache[url] = value;
    while (_cache.length > maxEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  // returns the cached aspect ratio (width / height) for url, or null
  // if not cached or marked failed
  static double? getRatio(String url) {
    if (url.isEmpty) return null;
    final value = _touch(url);
    if (value == null || value <= 0) return null;
    return value;
  }

  // returns whether url was recorded as failed to load
  static bool isFailed(String url) {
    if (url.isEmpty) return false;
    return _touch(url) == _failedSentinel;
  }

  // records a valid positive finite aspectRatio for url
  static void putRatio(String url, double aspectRatio) {
    if (url.isEmpty || !aspectRatio.isFinite || aspectRatio <= 0) return;
    _insert(url, aspectRatio);
  }

  // records that url failed to load
  static void markFailed(String url) {
    if (url.isEmpty) return;
    _insert(url, _failedSentinel);
  }

  static void clear() => _cache.clear();

  @visibleForTesting
  static int get length => _cache.length;
}
