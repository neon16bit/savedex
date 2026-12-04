import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:savedex/data/models/saved_item_model.dart';
import 'package:savedex/data/services/redgifs_api_service.dart';

class MediaQualityOption {
  final int height;
  final String label;
  final String url;

  const MediaQualityOption({
    required this.height,
    required this.label,
    required this.url,
  });
}

class ResolvedMediaStream {
  final String videoUrl;
  final String? audioUrl;
  final Map<String, String> headers;
  final List<MediaQualityOption> qualities;
  final bool usedFallback;

  const ResolvedMediaStream({
    required this.videoUrl,
    this.audioUrl,
    required this.headers,
    this.qualities = const [],
    this.usedFallback = false,
  });
}

class GifDownloadOptions {
  final String? mp4Url;
  final String? gifUrl;

  const GifDownloadOptions({this.mp4Url, this.gifUrl});

  bool get hasMp4 => mp4Url != null && mp4Url!.isNotEmpty;
  bool get hasGif => gifUrl != null && gifUrl!.isNotEmpty;
  bool get hasBoth => hasMp4 && hasGif;
}

class MediaStreamResolver {
  static const String defaultBrowserUserAgent =
      RedGifsApiService.defaultUserAgent;

  final RedGifsApiService redGifsApiService;
  final String? Function() userAgentProvider;
  final http.Client _client;
  final bool _ownsClient;

  MediaStreamResolver({
    required this.redGifsApiService,
    required this.userAgentProvider,
    http.Client? client,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }

  String? get configuredUserAgent {
    final ua = userAgentProvider()?.trim();
    return (ua != null && ua.isNotEmpty) ? ua : null;
  }

  static bool _isHostOrSubdomain(String host, String rootDomain) {
    final lower = host.toLowerCase();
    return lower == rootDomain || lower.endsWith('.$rootDomain');
  }

  static Map<String, String> buildHeadersForUrl(Uri uri, {String? userAgent}) {
    final configured = (userAgent != null && userAgent.trim().isNotEmpty)
        ? userAgent.trim()
        : null;
    final host = uri.host.toLowerCase();

    if (_isHostOrSubdomain(host, 'redgifs.com')) {
      return {
        'User-Agent': configured ?? defaultBrowserUserAgent,
        'Referer': 'https://www.redgifs.com/',
        'Accept': '*/*',
      };
    }

    if (_isHostOrSubdomain(host, 'imgur.com')) {
      return {'User-Agent': defaultBrowserUserAgent, 'Accept': '*/*'};
    }

    return {
      'User-Agent': configured ?? defaultBrowserUserAgent,
      'Accept': '*/*',
    };
  }

  static bool isImgurGifvUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    return _isHostOrSubdomain(uri.host, 'imgur.com') &&
        uri.path.toLowerCase().endsWith('.gifv');
  }

  static String normalizeImgurGifvToMp4(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return url;
    if (!_isHostOrSubdomain(uri.host, 'imgur.com')) return url;
    if (!uri.path.toLowerCase().endsWith('.gifv')) return url;

    final newHost = uri.host.toLowerCase() == 'imgur.com'
        ? 'i.imgur.com'
        : uri.host;
    final newPath = '${uri.path.substring(0, uri.path.length - 5)}.mp4';
    return uri.replace(host: newHost, path: newPath).toString();
  }

  static String? normalizeImgurToGif(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return null;
    if (!_isHostOrSubdomain(uri.host, 'imgur.com')) return null;

    final lowerPath = uri.path.toLowerCase();
    if (lowerPath.endsWith('.gifv')) {
      final newHost = uri.host.toLowerCase() == 'imgur.com'
          ? 'i.imgur.com'
          : uri.host;
      final newPath = '${uri.path.substring(0, uri.path.length - 5)}.gif';
      return uri.replace(host: newHost, path: newPath).toString();
    }
    if (lowerPath.endsWith('.gif')) {
      return url;
    }
    return null;
  }

  static bool _isMp4CandidateUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final lowerPath = uri.path.toLowerCase();
    final formatParam = uri.queryParameters['format']?.toLowerCase();
    if (lowerPath.endsWith('.mp4') || formatParam == 'mp4') {
      return true;
    }
    return _isHostOrSubdomain(uri.host, 'v.redd.it') ||
        _isHostOrSubdomain(uri.host, 'redgifs.com');
  }

  static bool _isTrueGifCandidateUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final lowerPath = uri.path.toLowerCase();
    final formatParam = uri.queryParameters['format']?.toLowerCase();
    if (formatParam == 'mp4') {
      return false;
    }
    return lowerPath.endsWith('.gif');
  }

  static GifDownloadOptions resolveGifDownloadOptions({
    required SavedItem item,
    required String currentUrl,
    required bool isGalleryItem,
  }) {
    final candidates = <String>[
      currentUrl,
      if (!isGalleryItem) ...[
        if (item.mediaUrl != null && item.mediaUrl!.trim().isNotEmpty)
          item.mediaUrl!,
        if (item.url != null && item.url!.trim().isNotEmpty) item.url!,
      ],
    ];

    String? mp4Candidate;
    String? gifCandidate;

    for (final raw in candidates) {
      final trimmed = raw.trim();
      if (trimmed.isEmpty) continue;

      if (isImgurGifvUrl(trimmed)) {
        mp4Candidate ??= normalizeImgurGifvToMp4(trimmed);
        gifCandidate ??= normalizeImgurToGif(trimmed);
        continue;
      }

      if (mp4Candidate == null && _isMp4CandidateUrl(trimmed)) {
        mp4Candidate = trimmed;
      }
      if (gifCandidate == null && _isTrueGifCandidateUrl(trimmed)) {
        gifCandidate = trimmed;
      }
    }

    return GifDownloadOptions(mp4Url: mp4Candidate, gifUrl: gifCandidate);
  }

  Future<ResolvedMediaStream> resolveStream(
    String url, {
    String? fallbackUrl,
    bool isGif = false,
    bool forDownload = false,
  }) async {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) {
      return ResolvedMediaStream(
        videoUrl: trimmed,
        headers: buildHeadersForUrl(Uri(), userAgent: configuredUserAgent),
      );
    }

    if (isImgurGifvUrl(trimmed)) {
      final normalized = normalizeImgurGifvToMp4(trimmed);
      final normalizedUri = Uri.parse(normalized);
      return ResolvedMediaStream(
        videoUrl: normalized,
        headers: buildHeadersForUrl(
          normalizedUri,
          userAgent: configuredUserAgent,
        ),
      );
    }

    final lowerHost = uri.host.toLowerCase();
    if (_isHostOrSubdomain(lowerHost, 'redgifs.com')) {
      return _resolveRedGifsStream(
        trimmed,
        uri,
        fallbackUrl: fallbackUrl,
        isGif: isGif,
        forDownload: forDownload,
      );
    }

    if (_isHostOrSubdomain(lowerHost, 'redd.it')) {
      return _resolveRedditStream(
        trimmed,
        uri,
        isGif: isGif,
        forDownload: forDownload,
      );
    }

    return ResolvedMediaStream(
      videoUrl: trimmed,
      headers: buildHeadersForUrl(uri, userAgent: configuredUserAgent),
    );
  }

  Future<ResolvedMediaStream> _resolveRedGifsStream(
    String url,
    Uri uri, {
    String? fallbackUrl,
    required bool isGif,
    required bool forDownload,
  }) async {
    final headers = buildHeadersForUrl(uri, userAgent: configuredUserAgent);
    if (uri.path.toLowerCase().endsWith('.mp4')) {
      return ResolvedMediaStream(videoUrl: url, headers: headers);
    }

    try {
      final info = await redGifsApiService.fetchVideoInfo(
        url,
        userAgent: configuredUserAgent,
      );
      if (info != null && info.bestUrl != null && info.bestUrl!.isNotEmpty) {
        final qualities = <MediaQualityOption>[
          if (info.hdUrl != null && info.hdUrl!.isNotEmpty)
            MediaQualityOption(height: 1080, label: 'HD', url: info.hdUrl!),
          if (info.sdUrl != null && info.sdUrl!.isNotEmpty)
            MediaQualityOption(height: 540, label: 'SD', url: info.sdUrl!),
        ];
        final bestUri = Uri.tryParse(info.bestUrl!) ?? uri;
        return ResolvedMediaStream(
          videoUrl: info.bestUrl!,
          headers: buildHeadersForUrl(bestUri, userAgent: configuredUserAgent),
          qualities: qualities,
        );
      }
    } catch (e) {
      debugPrint('RedGifs resolve fallback: $e');
    }

    if (fallbackUrl != null && fallbackUrl.isNotEmpty && fallbackUrl != url) {
      final fallbackResolved = await resolveStream(
        fallbackUrl,
        isGif: isGif,
        forDownload: forDownload,
      );
      return ResolvedMediaStream(
        videoUrl: fallbackResolved.videoUrl,
        audioUrl: fallbackResolved.audioUrl,
        headers: fallbackResolved.headers,
        qualities: fallbackResolved.qualities,
        usedFallback: true,
      );
    }

    return ResolvedMediaStream(videoUrl: url, headers: headers);
  }

  Future<ResolvedMediaStream> _resolveRedditStream(
    String url,
    Uri uri, {
    required bool isGif,
    required bool forDownload,
  }) async {
    final headers = buildHeadersForUrl(uri, userAgent: configuredUserAgent);
    final lowerHost = uri.host.toLowerCase();
    final lowerPath = uri.path.toLowerCase();

    // HLSPlaylist.m3u8 (any *.redd.it host)
    if (lowerPath.endsWith('.m3u8')) {
      final resolved = await _resolveRedditHlsPlaylist(
        originalUrl: url,
        playlistUri: uri,
        headers: headers,
        isGif: isGif,
        forDownload: forDownload,
      );
      if (resolved != null) return resolved;
      return ResolvedMediaStream(videoUrl: url, headers: headers);
    }

    if (lowerHost != 'v.redd.it') {
      return ResolvedMediaStream(videoUrl: url, headers: headers);
    }

    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();

    // v.redd.it/<id>
    if (segments.length == 1 && !segments.first.contains('.')) {
      final playlistUri = uri.replace(
        path: '/${segments.first}/HLSPlaylist.m3u8',
        query: null,
      );
      final resolved = await _resolveRedditHlsPlaylist(
        originalUrl: url,
        playlistUri: playlistUri,
        headers: headers,
        isGif: isGif,
        forDownload: forDownload,
      );
      if (resolved != null) return resolved;
      return ResolvedMediaStream(videoUrl: url, headers: headers);
    }

    // direct v.redd.it/<id>/CMAF_<h>.mp4 or DASH_<h>.mp4
    if (lowerPath.endsWith('.mp4') && segments.length >= 2) {
      final playlistUri = uri.resolve('HLSPlaylist.m3u8');
      final fromPlaylist = await _resolveRedditHlsPlaylist(
        originalUrl: url,
        playlistUri: playlistUri,
        headers: headers,
        isGif: isGif,
        forDownload: forDownload,
      );
      if (fromPlaylist != null) {
        return fromPlaylist;
      }

      String? audioUrl;
      if (!isGif) {
        audioUrl = await _probeRedditAudio(uri, headers);
      }

      return ResolvedMediaStream(
        videoUrl: url,
        audioUrl: audioUrl,
        headers: headers,
      );
    }

    return ResolvedMediaStream(videoUrl: url, headers: headers);
  }

  Future<ResolvedMediaStream?> _resolveRedditHlsPlaylist({
    required String originalUrl,
    required Uri playlistUri,
    required Map<String, String> headers,
    required bool isGif,
    required bool forDownload,
  }) async {
    try {
      final res = await _client
          .get(playlistUri, headers: headers)
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;

      final playlist = res.body;
      final videoMatches = RegExp(
        r'\b(CMAF|HLS)_(\d+)\.m3u8\b',
        caseSensitive: false,
      ).allMatches(playlist).toList();

      if (videoMatches.isEmpty) return null;

      // prefer CMAF (.mp4) over HLS (.ts) when both exist for the same height
      final qualityMap = <int, ({String prefix, MediaQualityOption option})>{};
      for (final match in videoMatches) {
        final rawFile = match.group(0)!;
        final prefix = match.group(1)!.toUpperCase();
        final height = int.tryParse(match.group(2) ?? '0') ?? 0;
        if (height <= 0) continue;

        final existing = qualityMap[height];
        if (existing != null && existing.prefix == 'CMAF') {
          continue;
        }
        if (existing != null && prefix != 'CMAF') {
          continue;
        }

        final ext = prefix == 'CMAF' ? '.mp4' : '.ts';
        final directFileName = rawFile.replaceAll(
          RegExp(r'\.m3u8$', caseSensitive: false),
          ext,
        );
        final resolvedUrl = playlistUri.resolve(directFileName).toString();
        qualityMap[height] = (
          prefix: prefix,
          option: MediaQualityOption(
            height: height,
            label: '${height}p',
            url: resolvedUrl,
          ),
        );
      }

      if (qualityMap.isEmpty) return null;

      final sortedEntries = qualityMap.entries.toList()
        ..sort((a, b) => b.key.compareTo(a.key));

      var qualities = sortedEntries.map((e) => e.value.option).toList();
      var selectedVideoUrl = qualities.first.url;

      if (forDownload && sortedEntries.first.value.prefix == 'HLS') {
        final topHeight = sortedEntries.first.key;
        final dashCandidate = playlistUri.resolve('DASH_$topHeight.mp4');
        if (await _probeExists(dashCandidate, headers)) {
          selectedVideoUrl = dashCandidate.toString();
          qualities = [
            MediaQualityOption(
              height: topHeight,
              label: '${topHeight}p',
              url: selectedVideoUrl,
            ),
            ...qualities.skip(1),
          ];
        }
      }

      String? audioUrl;
      if (!isGif) {
        audioUrl = await _resolvePlaylistAudioUrl(
          playlist: playlist,
          baseUri: playlistUri,
          headers: headers,
          forDownload: forDownload,
        );
      }

      return ResolvedMediaStream(
        videoUrl: selectedVideoUrl,
        audioUrl: audioUrl,
        headers: headers,
        qualities: qualities,
      );
    } catch (e) {
      debugPrint('Reddit HLS resolve fallback ($originalUrl): $e');
      return null;
    }
  }

  Future<String?> _resolvePlaylistAudioUrl({
    required String playlist,
    required Uri baseUri,
    required Map<String, String> headers,
    required bool forDownload,
  }) async {
    final audioMatches = RegExp(
      r'\b(CMAF|HLS)_AUDIO_(\d+)(?:_K)?\.m3u8\b',
      caseSensitive: false,
    ).allMatches(playlist).toList();

    final cmafCandidates = <({int bitrate, String url})>[];
    final hlsCandidates = <({int bitrate, String url})>[];

    for (final match in audioMatches) {
      final rawAudioM3u8 = match.group(0)!;
      final prefix = match.group(1)!.toUpperCase();
      final bitrate = int.tryParse(match.group(2) ?? '0') ?? 0;
      final ext = prefix == 'CMAF' ? '.mp4' : '.aac';
      final fileName = rawAudioM3u8.replaceAll(
        RegExp(r'\.m3u8$', caseSensitive: false),
        ext,
      );
      final directUrl = baseUri.resolve(fileName).toString();
      if (prefix == 'CMAF') {
        cmafCandidates.add((bitrate: bitrate, url: directUrl));
      } else {
        hlsCandidates.add((bitrate: bitrate, url: directUrl));
      }
    }

    cmafCandidates.sort((a, b) => b.bitrate.compareTo(a.bitrate));
    hlsCandidates.sort((a, b) => b.bitrate.compareTo(a.bitrate));

    if (cmafCandidates.isNotEmpty) {
      return cmafCandidates.first.url;
    }

    if (forDownload && hlsCandidates.isNotEmpty) {
      final probedDashAudio = await _probeRedditAudio(
        baseUri,
        headers,
        candidates: const [
          'DASH_AUDIO_128.mp4',
          'DASH_AUDIO_64.mp4',
          'DASH_audio.mp4',
        ],
      );
      if (probedDashAudio != null) {
        return probedDashAudio;
      }
    }

    if (hlsCandidates.isNotEmpty) {
      return hlsCandidates.first.url;
    }

    return null;
  }

  Future<String?> _probeRedditAudio(
    Uri baseUri,
    Map<String, String> headers, {
    List<String> candidates = const [
      'CMAF_AUDIO_128.mp4',
      'CMAF_AUDIO_64.mp4',
      'DASH_AUDIO_128.mp4',
      'DASH_AUDIO_64.mp4',
      'DASH_audio.mp4',
    ],
  }) async {
    for (final candidate in candidates) {
      final probeUri = baseUri.resolve(candidate);
      if (await _probeExists(probeUri, headers)) {
        return probeUri.toString();
      }
    }
    return null;
  }

  Future<bool> _probeExists(Uri uri, Map<String, String> headers) async {
    try {
      final res = await _client
          .head(uri, headers: headers)
          .timeout(const Duration(seconds: 4));
      final contentType = res.headers['content-type']?.toLowerCase() ?? '';
      return res.statusCode == 200 && !contentType.contains('text/html');
    } catch (_) {
      return false;
    }
  }
}
