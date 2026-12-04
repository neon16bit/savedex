import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

class RedGifsVideoInfo {
  final String id;
  final String? hdUrl;
  final String? sdUrl;
  final String? posterUrl;
  final bool hasAudio;
  final double? duration;
  final int? width;
  final int? height;

  const RedGifsVideoInfo({
    required this.id,
    this.hdUrl,
    this.sdUrl,
    this.posterUrl,
    this.hasAudio = false,
    this.duration,
    this.width,
    this.height,
  });

  String? get bestUrl => hdUrl ?? sdUrl;
}

class RedGifsApiService {
  final http.Client _client;
  String? _cachedToken;
  DateTime? _tokenExpiry;

  RedGifsApiService({http.Client? client}) : _client = client ?? http.Client();

  void dispose() {
    _client.close();
  }

  static const String defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static String? extractId(String urlOrId) {
    final trimmed = urlOrId.trim();
    if (trimmed.isEmpty) return null;

    final withoutFragment = trimmed.split('#').first;
    final uri = Uri.tryParse(withoutFragment);
    if (uri == null || !withoutFragment.contains('/')) {
      final clean = withoutFragment.split('?').first.trim();
      if (clean.isEmpty || _looksLikeMediaFilename(clean)) return null;
      return clean;
    }

    final pathSegments = uri.pathSegments
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (pathSegments.isEmpty) return null;

    final watchIndex = pathSegments.indexWhere(
      (s) => s.toLowerCase() == 'watch' || s.toLowerCase() == 'ifr',
    );
    if (watchIndex != -1 && watchIndex + 1 < pathSegments.length) {
      final candidate = pathSegments[watchIndex + 1];
      if (candidate.isEmpty || _looksLikeMediaFilename(candidate)) return null;
      return candidate;
    }

    final candidate = pathSegments.last;
    if (candidate.isEmpty || _looksLikeMediaFilename(candidate)) return null;
    return candidate;
  }

  static bool _looksLikeMediaFilename(String segment) {
    final lower = segment.toLowerCase();
    return lower.endsWith('.mp4') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.m3u8');
  }

  Map<String, String> _buildHeaders(String? userAgent, {String? token}) {
    final ua = (userAgent != null && userAgent.trim().isNotEmpty)
        ? userAgent.trim()
        : defaultUserAgent;
    return {
      'Accept': 'application/json',
      'User-Agent': ua,
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  Future<String?> getTemporaryToken({String? userAgent}) async {
    if (_cachedToken != null &&
        _tokenExpiry != null &&
        DateTime.now().isBefore(_tokenExpiry!)) {
      return _cachedToken;
    }

    try {
      final res = await _client
          .get(
            Uri.parse('https://api.redgifs.com/v2/auth/temporary'),
            headers: _buildHeaders(userAgent),
          )
          .timeout(const Duration(seconds: 8));

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        _cachedToken = data['token'] as String?;
        _tokenExpiry = DateTime.now().add(const Duration(hours: 12));
        return _cachedToken;
      } else {
        debugPrint('RedGifs auth failed with HTTP ${res.statusCode}');
      }
    } catch (e) {
      debugPrint('RedGifs temporary token error: $e');
    }
    return null;
  }

  Future<RedGifsVideoInfo?> fetchVideoInfo(
    String urlOrId, {
    String? userAgent,
    bool retryOnAuthFailure = true,
  }) async {
    final id = extractId(urlOrId);
    if (id == null || id.isEmpty) return null;

    final token = await getTemporaryToken(userAgent: userAgent);
    if (token == null) return null;

    try {
      final res = await _client
          .get(
            Uri.parse('https://api.redgifs.com/v2/gifs/$id'),
            headers: _buildHeaders(userAgent, token: token),
          )
          .timeout(const Duration(seconds: 8));

      if (res.statusCode == 401 || res.statusCode == 403) {
        _cachedToken = null;
        _tokenExpiry = null;
        if (retryOnAuthFailure) {
          return await fetchVideoInfo(
            urlOrId,
            userAgent: userAgent,
            retryOnAuthFailure: false,
          );
        }
        return null;
      }

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final gif = data['gif'] as Map<String, dynamic>?;
        if (gif == null) return null;

        final urls = gif['urls'] as Map<String, dynamic>?;
        final hd = urls?['hd'] as String?;
        final sd = urls?['sd'] as String?;
        final poster = urls?['poster'] as String?;
        final hasAudio = gif['hasAudio'] == true;
        final duration = (gif['duration'] as num?)?.toDouble();
        final width = (gif['width'] as num?)?.toInt();
        final height = (gif['height'] as num?)?.toInt();

        return RedGifsVideoInfo(
          id: id,
          hdUrl: hd,
          sdUrl: sd,
          posterUrl: poster,
          hasAudio: hasAudio,
          duration: duration,
          width: width,
          height: height,
        );
      }
    } catch (e) {
      debugPrint('RedGifs fetchVideoInfo error: $e');
    }
    return null;
  }
}
