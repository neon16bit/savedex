import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:savedex/data/models/saved_item_model.dart';
import 'package:savedex/data/services/media_stream_resolver.dart';
import 'package:savedex/data/services/mp4_muxer.dart';

enum MediaDownloadKind { image, video, gif }

class MediaDownloadException implements Exception {
  final String message;
  final int? statusCode;

  const MediaDownloadException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class DownloadedTempMedia {
  final File file;
  final String extension;
  final String mimeType;
  final bool audioUnavailableNotice;

  const DownloadedTempMedia({
    required this.file,
    required this.extension,
    required this.mimeType,
    this.audioUnavailableNotice = false,
  });
}

class MediaSaveResult {
  final bool cancelled;
  final bool alreadyInProgress;
  final String? savedPath;
  final bool savedToGallery;
  final bool audioUnavailableNotice;

  const MediaSaveResult({
    this.cancelled = false,
    this.alreadyInProgress = false,
    this.savedPath,
    this.savedToGallery = false,
    this.audioUnavailableNotice = false,
  });
}

class _StreamDownloadOutcome {
  final File file;
  final String? contentType;
  final Uint8List headerBytes;
  final int totalBytes;
  final Uri finalUri;

  const _StreamDownloadOutcome({
    required this.file,
    required this.contentType,
    required this.headerBytes,
    required this.totalBytes,
    required this.finalUri,
  });
}

class MediaDownloadService {
  static const int _maxRedirects = 5;
  static const Duration _chunkIdleTimeout = Duration(seconds: 30);
  static int _tempCounter = 0;

  final MediaStreamResolver streamResolver;
  final http.Client _client;
  final bool _ownsClient;
  final Set<String> _inFlightKeys = {};

  MediaDownloadService({required this.streamResolver, http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }

  String? get _configuredUserAgent => streamResolver.configuredUserAgent;

  String _downloadKey(String url, MediaDownloadKind kind) =>
      '${kind.name}:${url.trim()}';

  bool isDownloading(String url, MediaDownloadKind kind) =>
      _inFlightKeys.contains(_downloadKey(url, kind));

  Future<DownloadedTempMedia> downloadToTempFile({
    required String url,
    String? fallbackUrl,
    required MediaDownloadKind kind,
    Directory? tempDirectory,
  }) async {
    final baseTempDir = tempDirectory ?? await getTemporaryDirectory();

    if (kind == MediaDownloadKind.video) {
      return _downloadVideo(
        url: url,
        fallbackUrl: fallbackUrl,
        baseTempDir: baseTempDir,
      );
    }

    if (kind == MediaDownloadKind.gif) {
      final targetUrl = MediaStreamResolver.normalizeImgurToGif(url) ?? url;
      return _downloadDirectImageOrGif(
        url: targetUrl,
        kind: MediaDownloadKind.gif,
        baseTempDir: baseTempDir,
      );
    }

    return _downloadDirectImageOrGif(
      url: url,
      kind: MediaDownloadKind.image,
      baseTempDir: baseTempDir,
    );
  }

  Future<MediaSaveResult> downloadAndSave({
    required SavedItem item,
    required String url,
    required MediaDownloadKind kind,
    String? fallbackUrl,
    @visibleForTesting Directory? tempDirectory,
  }) async {
    final key = _downloadKey(url, kind);
    if (_inFlightKeys.contains(key)) {
      return const MediaSaveResult(alreadyInProgress: true);
    }
    _inFlightKeys.add(key);

    DownloadedTempMedia? downloaded;
    try {
      downloaded = await downloadToTempFile(
        url: url,
        fallbackUrl: fallbackUrl,
        kind: kind,
        tempDirectory: tempDirectory,
      );

      final filename = _buildFilename(item.title, downloaded.extension);
      final isDesktopPlatform =
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux;

      if (isDesktopPlatform) {
        final saveUri = await FilePickerPlatform.instance.saveFile(
          dialogTitle: 'Save File',
          fileName: filename,
          mimeType: downloaded.mimeType,
          bytes: Uint8List(0),
        );
        if (saveUri == null) {
          return const MediaSaveResult(cancelled: true);
        }

        if (saveUri.scheme != 'file') {
          throw const MediaDownloadException('Unsupported save location.');
        }

        final destPath = saveUri.toFilePath();
        await downloaded.file.copy(destPath);
        return MediaSaveResult(
          savedPath: destPath,
          audioUnavailableNotice: downloaded.audioUnavailableNotice,
        );
      }

      final hasPermission = await Gal.hasPermission(toAlbum: true);
      if (!hasPermission) {
        final granted = await Gal.requestPermission(toAlbum: true);
        if (!granted) {
          throw const MediaDownloadException(
            'Gallery permission is required to save media.',
          );
        }
      }

      if (kind == MediaDownloadKind.video ||
          downloaded.mimeType.startsWith('video/')) {
        await Gal.putVideo(downloaded.file.path, album: 'Savedex');
      } else {
        await Gal.putImage(downloaded.file.path, album: 'Savedex');
      }

      return MediaSaveResult(
        savedToGallery: true,
        audioUnavailableNotice: downloaded.audioUnavailableNotice,
      );
    } finally {
      _inFlightKeys.remove(key);
      await _safeDelete(downloaded?.file);
    }
  }

  Future<DownloadedTempMedia> _downloadVideo({
    required String url,
    required String? fallbackUrl,
    required Directory baseTempDir,
  }) async {
    ResolvedMediaStream? resolved;
    try {
      resolved = await streamResolver.resolveStream(
        url,
        fallbackUrl: fallbackUrl,
        isGif: false,
        forDownload: true,
      );

      final targetUri = Uri.tryParse(resolved.videoUrl);
      if (targetUri == null || !targetUri.hasScheme) {
        throw const MediaDownloadException('Invalid video URL.');
      }

      final videoTempFile = _createTempFile(baseTempDir, 'video', 'tmp');
      File? cleanupVideoFile = videoTempFile;
      File? audioTempFile;
      File? muxedTempFile;

      try {
        final videoOutcome = await _streamToFile(
          uri: targetUri,
          headers: resolved.headers,
          destination: videoTempFile,
        );

        final videoFormat = _validateAndDetectVideoFormat(videoOutcome);
        final finalVideoFile = await _renameWithExtension(
          videoTempFile,
          videoFormat.extension,
        );
        cleanupVideoFile = finalVideoFile;

        var audioUnavailableNotice = false;
        final audioUrl = resolved.audioUrl;
        if (audioUrl != null &&
            audioUrl.isNotEmpty &&
            videoFormat.extension == 'mp4' &&
            audioUrl.split('?').first.toLowerCase().endsWith('.mp4')) {
          final audioUri = Uri.tryParse(audioUrl);
          if (audioUri != null && audioUri.hasScheme) {
            audioTempFile = _createTempFile(baseTempDir, 'audio', 'mp4');
            final audioHeaders = MediaStreamResolver.buildHeadersForUrl(
              audioUri,
              userAgent: _configuredUserAgent,
            );
            try {
              final audioOutcome = await _streamToFile(
                uri: audioUri,
                headers: audioHeaders,
                destination: audioTempFile,
              );
              if (_isValidAudioMp4(audioOutcome)) {
                muxedTempFile = _createTempFile(baseTempDir, 'muxed', 'mp4');
                await Mp4Muxer.muxFiles(
                  videoFile: finalVideoFile,
                  audioFile: audioTempFile,
                  outputFile: muxedTempFile,
                );
                await _safeDelete(finalVideoFile);
                await _safeDelete(audioTempFile);
                return DownloadedTempMedia(
                  file: muxedTempFile,
                  extension: 'mp4',
                  mimeType: 'video/mp4',
                );
              } else {
                audioUnavailableNotice = true;
                await _safeDelete(audioTempFile);
              }
            } on MediaDownloadException catch (e) {
              if (e.statusCode != 403 && e.statusCode != 404) {
                audioUnavailableNotice = true;
              }
              await _safeDelete(audioTempFile);
            } on Mp4MuxException catch (e) {
              debugPrint('MP4 mux fallback to video-only: $e');
              audioUnavailableNotice = true;
              await _safeDelete(audioTempFile);
              await _safeDelete(muxedTempFile);
            } catch (e) {
              debugPrint('Audio download fallback to video-only: $e');
              audioUnavailableNotice = true;
              await _safeDelete(audioTempFile);
              await _safeDelete(muxedTempFile);
            }
          }
        } else if (audioUrl != null &&
            audioUrl.isNotEmpty &&
            (!audioUrl.split('?').first.toLowerCase().endsWith('.mp4') ||
                videoFormat.extension != 'mp4')) {
          audioUnavailableNotice = true;
        }

        return DownloadedTempMedia(
          file: finalVideoFile,
          extension: videoFormat.extension,
          mimeType: videoFormat.mimeType,
          audioUnavailableNotice: audioUnavailableNotice,
        );
      } catch (_) {
        await _safeDelete(cleanupVideoFile);
        await _safeDelete(audioTempFile);
        await _safeDelete(muxedTempFile);
        rethrow;
      }
    } catch (_) {
      final alreadyTriedFallback = resolved?.usedFallback ?? false;
      if (!alreadyTriedFallback &&
          fallbackUrl != null &&
          fallbackUrl.trim().isNotEmpty &&
          fallbackUrl.trim() != url.trim()) {
        return _downloadVideo(
          url: fallbackUrl,
          fallbackUrl: null,
          baseTempDir: baseTempDir,
        );
      }
      rethrow;
    }
  }

  Future<DownloadedTempMedia> _downloadDirectImageOrGif({
    required String url,
    required MediaDownloadKind kind,
    required Directory baseTempDir,
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme) {
      throw const MediaDownloadException('Invalid media URL.');
    }

    final headers = MediaStreamResolver.buildHeadersForUrl(
      uri,
      userAgent: _configuredUserAgent,
    );
    final tempFile = _createTempFile(baseTempDir, 'media', 'tmp');

    try {
      final outcome = await _streamToFile(
        uri: uri,
        headers: headers,
        destination: tempFile,
      );

      final format = kind == MediaDownloadKind.gif
          ? _validateAndDetectGifFormat(outcome)
          : _validateAndDetectImageFormat(outcome);
      final finalFile = await _renameWithExtension(tempFile, format.extension);

      return DownloadedTempMedia(
        file: finalFile,
        extension: format.extension,
        mimeType: format.mimeType,
      );
    } catch (_) {
      await _safeDelete(tempFile);
      rethrow;
    }
  }

  Future<_StreamDownloadOutcome> _streamToFile({
    required Uri uri,
    required Map<String, String> headers,
    required File destination,
  }) async {
    var currentUri = uri;
    var currentHeaders = Map<String, String>.from(headers);

    for (var redirect = 0; redirect <= _maxRedirects; redirect++) {
      final request = http.Request('GET', currentUri)
        ..followRedirects = false
        ..headers.addAll(currentHeaders);

      final streamedResponse = await _client
          .send(request)
          .timeout(_chunkIdleTimeout);

      final status = streamedResponse.statusCode;
      if (status == 301 ||
          status == 302 ||
          status == 303 ||
          status == 307 ||
          status == 308) {
        final location = streamedResponse.headers['location'];
        await streamedResponse.stream.drain<void>();
        if (location == null || location.isEmpty || redirect == _maxRedirects) {
          throw MediaDownloadException(
            'Too many or invalid redirects ($status).',
            statusCode: status,
          );
        }
        currentUri = currentUri.resolve(location);
        currentHeaders = MediaStreamResolver.buildHeadersForUrl(
          currentUri,
          userAgent: _configuredUserAgent,
        );
        continue;
      }

      if (status != 200) {
        await streamedResponse.stream.drain<void>();
        throw MediaDownloadException('HTTP $status', statusCode: status);
      }

      final sink = destination.openWrite();
      final headerBuffer = BytesBuilder(copy: false);
      var totalBytes = 0;

      try {
        final streamWithTimeout = streamedResponse.stream.timeout(
          _chunkIdleTimeout,
          onTimeout: (eventSink) {
            eventSink.addError(
              TimeoutException(
                'Download stalled after ${_chunkIdleTimeout.inSeconds}s.',
              ),
            );
          },
        );

        await for (final chunk in streamWithTimeout) {
          if (chunk.isEmpty) continue;
          totalBytes += chunk.length;
          if (headerBuffer.length < 200) {
            final remaining = 200 - headerBuffer.length;
            headerBuffer.add(
              chunk.length <= remaining ? chunk : chunk.sublist(0, remaining),
            );
          }
          sink.add(chunk);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (totalBytes == 0) {
        throw const MediaDownloadException('Server returned an empty file.');
      }

      final rawCt = streamedResponse.headers['content-type'] ?? '';
      final normalizedCt = rawCt.split(';').first.trim().toLowerCase();

      return _StreamDownloadOutcome(
        file: destination,
        contentType: normalizedCt.isEmpty ? null : normalizedCt,
        headerBytes: headerBuffer.takeBytes(),
        totalBytes: totalBytes,
        finalUri: currentUri,
      );
    }

    throw const MediaDownloadException('Redirect limit exceeded.');
  }

  ({String extension, String mimeType}) _validateAndDetectVideoFormat(
    _StreamDownloadOutcome outcome,
  ) {
    _rejectTextOrPlaylistPayload(outcome, expectedLabel: 'video');

    final ct = outcome.contentType ?? '';
    final bytes = outcome.headerBytes;

    if (_isGifMagic(bytes) || ct == 'image/gif') {
      throw const MediaDownloadException(
        'Server returned a GIF image instead of a video.',
      );
    }
    if (_isPngMagic(bytes) ||
        _isJpegMagic(bytes) ||
        _isWebpMagic(bytes) ||
        ct.startsWith('image/')) {
      throw const MediaDownloadException(
        'Server returned an image instead of a video.',
      );
    }

    if (_isMp4Magic(bytes)) {
      return (extension: 'mp4', mimeType: 'video/mp4');
    }
    if (_isWebmMagic(bytes) || ct == 'video/webm') {
      return (extension: 'webm', mimeType: 'video/webm');
    }
    if (ct == 'video/quicktime' ||
        outcome.finalUri.path.toLowerCase().endsWith('.mov')) {
      return (extension: 'mov', mimeType: 'video/quicktime');
    }
    if (_isMpegTsMagic(bytes) ||
        (bytes.isNotEmpty &&
            bytes[0] == 0x47 &&
            (ct == 'video/mp2t' ||
                outcome.finalUri.path.toLowerCase().endsWith('.ts')))) {
      return (extension: 'ts', mimeType: 'video/mp2t');
    }
    if (ct == 'video/mp4') {
      return (extension: 'mp4', mimeType: 'video/mp4');
    }

    throw MediaDownloadException(
      'Unsupported video format${ct.isNotEmpty ? ' ($ct)' : ''}.',
    );
  }

  ({String extension, String mimeType}) _validateAndDetectGifFormat(
    _StreamDownloadOutcome outcome,
  ) {
    _rejectTextOrPlaylistPayload(outcome, expectedLabel: 'GIF');

    final ct = outcome.contentType ?? '';
    final bytes = outcome.headerBytes;

    if (_isMp4Magic(bytes) || _isWebmMagic(bytes) || ct.startsWith('video/')) {
      throw const MediaDownloadException(
        'Server returned a video instead of a GIF image.',
      );
    }
    if (_isGifMagic(bytes) || ct == 'image/gif') {
      return (extension: 'gif', mimeType: 'image/gif');
    }

    throw MediaDownloadException(
      'Expected a GIF image, received ${ct.isNotEmpty ? ct : 'unknown format'}.',
    );
  }

  ({String extension, String mimeType}) _validateAndDetectImageFormat(
    _StreamDownloadOutcome outcome,
  ) {
    _rejectTextOrPlaylistPayload(outcome, expectedLabel: 'image');

    final ct = outcome.contentType ?? '';
    final bytes = outcome.headerBytes;

    if (_isMp4Magic(bytes) || _isWebmMagic(bytes) || ct.startsWith('video/')) {
      throw const MediaDownloadException(
        'Server returned a video instead of an image.',
      );
    }

    if (_isPngMagic(bytes)) {
      return (extension: 'png', mimeType: 'image/png');
    }
    if (_isWebpMagic(bytes)) {
      return (extension: 'webp', mimeType: 'image/webp');
    }
    if (_isGifMagic(bytes)) {
      return (extension: 'gif', mimeType: 'image/gif');
    }
    if (_isJpegMagic(bytes)) {
      return (extension: 'jpg', mimeType: 'image/jpeg');
    }

    if (ct == 'image/png') return (extension: 'png', mimeType: 'image/png');
    if (ct == 'image/webp') return (extension: 'webp', mimeType: 'image/webp');
    if (ct == 'image/gif') return (extension: 'gif', mimeType: 'image/gif');
    if (ct == 'image/jpeg' || ct == 'image/jpg') {
      return (extension: 'jpg', mimeType: 'image/jpeg');
    }

    final lowerPath = outcome.finalUri.path.toLowerCase();
    if (lowerPath.endsWith('.png')) {
      return (extension: 'png', mimeType: 'image/png');
    }
    if (lowerPath.endsWith('.webp')) {
      return (extension: 'webp', mimeType: 'image/webp');
    }
    if (lowerPath.endsWith('.gif')) {
      return (extension: 'gif', mimeType: 'image/gif');
    }
    if (lowerPath.endsWith('.jpg') ||
        lowerPath.endsWith('.jpeg') ||
        ct.startsWith('image/')) {
      return (extension: 'jpg', mimeType: 'image/jpeg');
    }

    throw MediaDownloadException('Unsupported image format ($ct).');
  }

  bool _isValidAudioMp4(_StreamDownloadOutcome outcome) {
    final ct = outcome.contentType ?? '';
    if (ct.contains('html') ||
        ct.contains('json') ||
        ct.contains('mpegurl') ||
        ct.startsWith('text/')) {
      return false;
    }
    return _isMp4Magic(outcome.headerBytes);
  }

  void _rejectTextOrPlaylistPayload(
    _StreamDownloadOutcome outcome, {
    required String expectedLabel,
  }) {
    final ct = outcome.contentType ?? '';
    if (ct.contains('text/html') || ct.contains('application/xhtml')) {
      throw MediaDownloadException(
        'Server returned an HTML page instead of $expectedLabel.',
      );
    }
    if (ct.contains('mpegurl') || ct.contains('m3u8')) {
      throw MediaDownloadException(
        'Server returned a streaming playlist instead of $expectedLabel.',
      );
    }
    if (ct.contains('json') || ct.contains('xml')) {
      throw MediaDownloadException(
        'Server returned $ct instead of $expectedLabel.',
      );
    }

    final snippet = utf8
        .decode(outcome.headerBytes, allowMalformed: true)
        .trimLeft()
        .toLowerCase();
    if (snippet.startsWith('<!doctype') ||
        snippet.startsWith('<html') ||
        snippet.startsWith('<head') ||
        snippet.startsWith('<?xml')) {
      throw MediaDownloadException(
        'Server returned an HTML/XML response instead of $expectedLabel.',
      );
    }
    if (snippet.startsWith('#extm3u')) {
      throw MediaDownloadException(
        'Server returned an HLS playlist instead of $expectedLabel.',
      );
    }
    if (ct.startsWith('text/')) {
      throw MediaDownloadException(
        'Server returned plain text instead of $expectedLabel.',
      );
    }
  }

  static bool _isMp4Magic(Uint8List bytes) {
    if (bytes.length < 8) return false;
    final box = latin1.decode(bytes.sublist(4, 8), allowInvalid: true);
    return box == 'ftyp' || box == 'styp' || box == 'moov' || box == 'mdat';
  }

  static bool _isWebmMagic(Uint8List bytes) {
    return bytes.length >= 4 &&
        bytes[0] == 0x1A &&
        bytes[1] == 0x45 &&
        bytes[2] == 0xDF &&
        bytes[3] == 0xA3;
  }

  static bool _isMpegTsMagic(Uint8List bytes) {
    return bytes.length >= 189 && bytes[0] == 0x47 && bytes[188] == 0x47;
  }

  static bool _isGifMagic(Uint8List bytes) {
    if (bytes.length < 6) return false;
    final sig = latin1.decode(bytes.sublist(0, 6), allowInvalid: true);
    return sig == 'GIF87a' || sig == 'GIF89a';
  }

  static bool _isPngMagic(Uint8List bytes) {
    return bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A;
  }

  static bool _isJpegMagic(Uint8List bytes) {
    return bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF;
  }

  static bool _isWebpMagic(Uint8List bytes) {
    if (bytes.length < 12) return false;
    return latin1.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
        latin1.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP';
  }

  File _createTempFile(Directory dir, String prefix, String extension) {
    final ts = DateTime.now().microsecondsSinceEpoch;
    final seq = _tempCounter++;
    return File(p.join(dir.path, 'savedex_${prefix}_${ts}_$seq.$extension'));
  }

  Future<File> _renameWithExtension(File file, String extension) async {
    final currentExt = p.extension(file.path).replaceFirst('.', '');
    if (currentExt.toLowerCase() == extension.toLowerCase()) {
      return file;
    }
    final withoutExt = p.withoutExtension(file.path);
    return file.rename('$withoutExt.$extension');
  }

  String _buildFilename(String title, String extension) {
    var baseName = 'savedex_media';
    if (title.trim().isNotEmpty) {
      final sanitized = title
          .trim()
          .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_')
          .replaceAll(RegExp(r'_+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), '');
      if (sanitized.isNotEmpty) {
        baseName = sanitized.length > 40
            ? sanitized.substring(0, 40)
            : sanitized;
      }
    }
    return '${baseName}_${DateTime.now().millisecondsSinceEpoch}.$extension';
  }

  Future<void> _safeDelete(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }
}
