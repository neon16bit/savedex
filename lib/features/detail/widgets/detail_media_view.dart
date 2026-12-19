import 'package:extended_image/extended_image.dart' hide MediaType;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:savedex/core/constants/constants.dart';
import 'package:savedex/core/providers/providers.dart';
import 'package:savedex/core/utils/external_url_launcher.dart';
import 'package:savedex/core/utils/media_aspect_ratio_cache.dart';
import 'package:savedex/core/utils/responsive_layout.dart';
import 'package:savedex/data/models/saved_item_model.dart';
import 'package:savedex/data/services/media_download_service.dart';
import 'package:savedex/data/services/media_stream_resolver.dart';
import 'package:savedex/features/detail/widgets/media_video_player.dart';
import 'package:savedex/shared/widgets/widgets.dart';

class ItemMediaView extends StatefulWidget {
  final SavedItem item;
  final int initialIndex;
  final ValueChanged<int>? onIndexChanged;
  final BorderRadius? borderRadius;
  final bool enableFrostedControls;
  final double? maxMediaHeight;

  const ItemMediaView({
    super.key,
    required this.item,
    this.initialIndex = 0,
    this.onIndexChanged,
    this.borderRadius,
    this.enableFrostedControls = false,
    this.maxMediaHeight,
  });

  @override
  State<ItemMediaView> createState() => _ItemMediaViewState();
}

class _ItemMediaViewState extends State<ItemMediaView> {
  late final PageController _pageController;
  late int _currentIndex;
  double? _galleryAspectRatio;

  bool get _isDesktop =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _galleryAspectRatio = _lookupGalleryAspectRatio(widget.item);
    _pageController = PageController(
      initialPage: _currentIndex,
      keepPage: false,
    );
  }

  @override
  void didUpdateWidget(covariant ItemMediaView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _currentIndex = widget.initialIndex;
      _galleryAspectRatio = _lookupGalleryAspectRatio(widget.item);
      if (_pageController.hasClients) {
        _pageController.jumpToPage(_currentIndex);
      }
    } else if (oldWidget.initialIndex != widget.initialIndex &&
        _currentIndex != widget.initialIndex) {
      _currentIndex = widget.initialIndex;
      if (_pageController.hasClients) {
        _pageController.jumpToPage(_currentIndex);
      }
    }
  }

  double? _lookupGalleryAspectRatio(SavedItem item) {
    final urls = item.galleryPreviewUrls;
    if (urls.isEmpty) return null;
    final cached = MediaAspectRatioCache.getRatio(urls.first);
    if (cached == null) return null;
    return cached.clamp(0.65, 1.8);
  }

  int _resolveCacheWidth(BuildContext context, double logicalWidth) {
    if (!logicalWidth.isFinite || logicalWidth <= 0) return 1000;
    final raw = (logicalWidth * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(320, 1000);
    return (((raw + 63) ~/ 64) * 64).clamp(320, 1000);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _openFullscreen([int? targetIndex]) async {
    final newIndex = await Navigator.of(context).push<int>(
      MaterialPageRoute(
        builder: (_) => FullscreenMediaViewer(
          item: widget.item,
          initialIndex: targetIndex ?? _currentIndex,
        ),
      ),
    );
    if (newIndex != null && mounted && newIndex != _currentIndex) {
      setState(() => _currentIndex = newIndex);
      widget.onIndexChanged?.call(newIndex);
      if (_pageController.hasClients) {
        _pageController.jumpToPage(newIndex);
      }
    }
  }

  bool _isIndexVideo(int index, List<String> urls) {
    final fullUrl = (index < widget.item.galleryImages.length)
        ? widget.item.galleryImages[index]
        : null;
    final previewUrl = (index < urls.length) ? urls[index] : null;

    return SavedItem.isVideoUrl(fullUrl) ||
        SavedItem.isVideoUrl(previewUrl) ||
        (fullUrl != null && fullUrl.toLowerCase().contains('format=mp4')) ||
        (previewUrl != null && previewUrl.toLowerCase().contains('format=mp4'));
  }

  bool _isIndexGif(int index, List<String> urls) {
    final fullUrl = (index < widget.item.galleryImages.length)
        ? widget.item.galleryImages[index]
        : null;
    final previewUrl = (index < urls.length) ? urls[index] : null;

    return SavedItem.isGifUrl(fullUrl) ||
        SavedItem.isGifUrl(previewUrl) ||
        (fullUrl != null && fullUrl.toLowerCase().contains('format=gif')) ||
        (previewUrl != null && previewUrl.toLowerCase().contains('format=gif'));
  }

  Widget _buildPlayBadge({required bool isVideo}) {
    final enableBlur = widget.enableFrostedControls;
    return FrostedSurface(
      enableBlur: enableBlur,
      blurSigma: 12.0,
      width: 44,
      height: 44,
      borderRadius: BorderRadius.circular(22),
      surfaceColor: Colors.black.withValues(alpha: enableBlur ? 0.48 : 0.65),
      borderColor: enableBlur ? Colors.white.withValues(alpha: 0.22) : null,
      child: Center(
        child: isVideo
            ? const Padding(
                padding: EdgeInsets.only(left: 2),
                child: Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 28,
                ),
              )
            : const Icon(Icons.gif_rounded, color: Colors.white, size: 28),
      ),
    );
  }

  Widget _buildImage(
    String url, {
    BoxFit fit = BoxFit.fitWidth,
    required ColorScheme colorScheme,
    bool isGallery = false,
    bool isFirstItem = false,
    double loadingHeight = 180,
    double failedHeight = 100,
    int cacheWidth = 1000,
  }) {
    return ExtendedImage.network(
      url,
      width: double.infinity,
      cacheWidth: cacheWidth,
      fit: fit,
      cache: true,
      retries: 1,
      printError: false,
      loadStateChanged: (state) {
        if (state.extendedImageLoadState == LoadState.loading) {
          return Container(
            height: loadingHeight,
            color: Colors.black,
            child: const Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: Colors.white70,
                ),
              ),
            ),
          );
        }
        if (state.extendedImageLoadState == LoadState.completed) {
          final info = state.extendedImageInfo;
          if (info != null && info.image.width > 0 && info.image.height > 0) {
            final rawRatio = info.image.width / info.image.height;
            MediaAspectRatioCache.putRatio(url, rawRatio);
            if (isGallery && (isFirstItem || _galleryAspectRatio == null)) {
              final r = rawRatio.clamp(0.65, 1.8);
              if (_galleryAspectRatio != r) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && (isFirstItem || _galleryAspectRatio == null)) {
                    setState(() => _galleryAspectRatio = r);
                  }
                });
              }
            }
          }
        }
        if (state.extendedImageLoadState == LoadState.failed) {
          MediaAspectRatioCache.markFailed(url);
          return Container(
            height: failedHeight,
            color: Colors.black,
            child: Center(
              child: Icon(
                widget.item.isVideo
                    ? Icons.videocam_rounded
                    : Icons.image_not_supported_outlined,
                size: 28,
                color: Colors.white54,
              ),
            ),
          );
        }
        return null;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final colorScheme = Theme.of(context).colorScheme;

    if (item.hasDisplayImage) {
      final urls = item.galleryPreviewUrls;
      final isGallery = item.mediaType == MediaType.gallery && urls.length > 1;
      final singleUrl = urls.isNotEmpty ? urls.first : item.displayImageUrl;

      Widget content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openFullscreen(),
        child: Container(
          width: double.infinity,
          color: isGallery ? Colors.black : colorScheme.surfaceContainerHigh,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (isGallery)
                LayoutBuilder(
                  builder: (context, constraints) {
                    final ratio = _galleryAspectRatio ?? (16 / 9);
                    final targetHeight = constraints.maxWidth / ratio;
                    final maxH = widget.maxMediaHeight;
                    final boundedHeight = maxH != null
                        ? targetHeight.clamp(maxH < 220.0 ? maxH : 220.0, maxH)
                        : targetHeight;
                    final cacheWidth = _resolveCacheWidth(
                      context,
                      constraints.maxWidth,
                    );
                    return SizedBox(
                      width: constraints.maxWidth,
                      height: boundedHeight,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          PageView.builder(
                            controller: _pageController,
                            itemCount: urls.length,
                            onPageChanged: (index) {
                              setState(() => _currentIndex = index);
                              widget.onIndexChanged?.call(index);
                            },
                            itemBuilder: (context, index) {
                              final isVid = _isIndexVideo(index, urls);
                              final isG = !isVid && _isIndexGif(index, urls);

                              return Stack(
                                alignment: Alignment.center,
                                children: [
                                  _buildImage(
                                    urls[index],
                                    fit: BoxFit.contain,
                                    colorScheme: colorScheme,
                                    isGallery: true,
                                    isFirstItem: index == 0,
                                    loadingHeight: boundedHeight,
                                    cacheWidth: cacheWidth,
                                  ),
                                  if (isVid || isG)
                                    _buildPlayBadge(isVideo: isVid),
                                ],
                              );
                            },
                          ),
                          Positioned(
                            top: 8,
                            right: 8,
                            child: _DetailGalleryCounter(
                              current: _currentIndex + 1,
                              total: urls.length,
                              enableBlur: widget.enableFrostedControls,
                            ),
                          ),
                          if (_isDesktop)
                            Positioned.fill(
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  _DetailGalleryButton(
                                    icon: Icons.chevron_left_rounded,
                                    enabled: _currentIndex > 0,
                                    enableBlur: widget.enableFrostedControls,
                                    onPressed: () =>
                                        _pageController.previousPage(
                                          duration: const Duration(
                                            milliseconds: 220,
                                          ),
                                          curve: Curves.easeOut,
                                        ),
                                  ),
                                  _DetailGalleryButton(
                                    icon: Icons.chevron_right_rounded,
                                    enabled: _currentIndex < urls.length - 1,
                                    enableBlur: widget.enableFrostedControls,
                                    onPressed: () => _pageController.nextPage(
                                      duration: const Duration(
                                        milliseconds: 220,
                                      ),
                                      curve: Curves.easeOut,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                )
              else if (singleUrl != null) ...[
                LayoutBuilder(
                  builder: (context, constraints) {
                    final isVid = item.isVideo || _isIndexVideo(0, urls);
                    final isG = !isVid && (item.isGif || _isIndexGif(0, urls));
                    final cacheWidth = _resolveCacheWidth(
                      context,
                      constraints.maxWidth,
                    );
                    final cachedRatio = MediaAspectRatioCache.getRatio(
                      singleUrl,
                    );
                    final double loadingHeight;
                    if (cachedRatio != null &&
                        constraints.hasBoundedWidth &&
                        constraints.maxWidth > 0) {
                      final naturalHeight = constraints.maxWidth / cachedRatio;
                      loadingHeight = widget.maxMediaHeight != null
                          ? naturalHeight.clamp(0.0, widget.maxMediaHeight!)
                          : naturalHeight;
                    } else if (MediaAspectRatioCache.isFailed(singleUrl)) {
                      loadingHeight = 100.0;
                    } else {
                      loadingHeight = widget.maxMediaHeight != null
                          ? 180.0.clamp(0.0, widget.maxMediaHeight!)
                          : 180.0;
                    }
                    final image = ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: widget.maxMediaHeight ?? double.infinity,
                      ),
                      child: _buildImage(
                        singleUrl,
                        fit: widget.maxMediaHeight != null
                            ? BoxFit.contain
                            : BoxFit.fitWidth,
                        colorScheme: colorScheme,
                        isGallery: false,
                        loadingHeight: loadingHeight,
                        cacheWidth: cacheWidth,
                      ),
                    );
                    return Stack(
                      alignment: Alignment.center,
                      children: [
                        image,
                        if (isVid || isG) _buildPlayBadge(isVideo: isVid),
                      ],
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      );

      return ClipRRect(
        borderRadius: widget.borderRadius ?? BorderRadius.zero,
        child: content,
      );
    }

    if (item.isPlayableMedia) {
      Widget content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openFullscreen(),
        child: Container(
          height: 90,
          width: double.infinity,
          color: colorScheme.surfaceContainerHigh,
          child: Center(
            child: FrostedSurface(
              enableBlur: widget.enableFrostedControls,
              blurSigma: 12.0,
              width: 48,
              height: 48,
              borderRadius: BorderRadius.circular(24),
              surfaceColor: widget.enableFrostedControls
                  ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.72)
                  : colorScheme.surfaceContainerHighest,
              borderColor: widget.enableFrostedControls
                  ? colorScheme.outlineVariant.withValues(alpha: 0.35)
                  : null,
              child: Center(
                child: item.isVideo
                    ? Padding(
                        padding: const EdgeInsets.only(left: 2),
                        child: Icon(
                          Icons.play_arrow_rounded,
                          size: 30,
                          color: colorScheme.primary,
                        ),
                      )
                    : Icon(
                        Icons.gif_rounded,
                        size: 30,
                        color: colorScheme.primary,
                      ),
              ),
            ),
          ),
        ),
      );

      if (widget.borderRadius != null) {
        content = ClipRRect(borderRadius: widget.borderRadius!, child: content);
      }
      return content;
    }

    return const SizedBox.shrink();
  }
}

class DetailMediaView extends ConsumerWidget {
  final SavedItem item;
  final int initialIndex;
  final ValueChanged<int>? onIndexChanged;
  final double? maxMediaHeight;
  final BorderRadius? mediaBorderRadius;
  final EdgeInsetsGeometry? mediaPadding;

  const DetailMediaView({
    super.key,
    required this.item,
    this.initialIndex = 0,
    this.onIndexChanged,
    this.maxMediaHeight,
    this.mediaBorderRadius,
    this.mediaPadding,
  });

  static bool _isSelfThreadUrl(SavedItem item, String rawUrl) {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;

    final host = uri.host.toLowerCase();
    final isRedditHost =
        host == 'reddit.com' ||
        host.endsWith('.reddit.com') ||
        host == 'redd.it';
    final isRelativeRedditPath = !uri.hasScheme && trimmed.startsWith('/');
    if (!isRedditHost && !isRelativeRedditPath) return false;

    final segments = uri.pathSegments
        .map((s) => s.toLowerCase())
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty) return false;

    final cleanId = item.id.trim().toLowerCase().replaceFirst(
      RegExp(r'^t[13]_'),
      '',
    );
    final cleanParentId = item.parentPostId?.trim().toLowerCase().replaceFirst(
      RegExp(r'^t[13]_'),
      '',
    );

    if (host == 'redd.it') {
      final target = segments.first;
      return target == cleanId ||
          (item.isCrosspost &&
              cleanParentId != null &&
              target == cleanParentId);
    }

    final commentsIdx = segments.indexOf('comments');
    if (commentsIdx == -1 || commentsIdx + 1 >= segments.length) {
      return false;
    }

    final postIdSegment = segments[commentsIdx + 1];
    // preserve links pointing to a specific comment inside a thread
    final targetsSpecificComment = commentsIdx + 3 < segments.length;
    if (targetsSpecificComment) return false;

    return postIdSegment == cleanId ||
        (item.isCrosspost &&
            cleanParentId != null &&
            postIdSegment == cleanParentId);
  }

  Future<void> _openExternalLink(BuildContext context, String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      showAppSnackBar(
        context,
        'This link is not a valid web URL',
        isError: true,
      );
      return;
    }

    var launched = false;
    try {
      launched = await ExternalUrlLauncher.launch(uri);
    } catch (_) {
      launched = false;
    }

    if (!launched && context.mounted) {
      showAppSnackBar(context, 'Could not open this link', isError: true);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    final enableFrosted = watchFrostedEffects(ref);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (item.hasDisplayImage || item.isPlayableMedia) ...[
          const SizedBox(height: 14),
          Padding(
            padding: mediaPadding ?? EdgeInsets.zero,
            child: ItemMediaView(
              item: item,
              initialIndex: initialIndex,
              onIndexChanged: onIndexChanged,
              enableFrostedControls: enableFrosted,
              maxMediaHeight: maxMediaHeight,
              borderRadius: mediaBorderRadius,
            ),
          ),
        ],

        if (item.url != null &&
            item.url!.trim().isNotEmpty &&
            !item.url!.contains('v.redd.it') &&
            !item.url!.contains('i.redd.it') &&
            !item.url!.contains('reddit.com/gallery') &&
            !_isSelfThreadUrl(item, item.url!) &&
            (item.mediaType == MediaType.link ||
                !item.hasDisplayImage && !item.isPlayableMedia)) ...[
          const SizedBox(height: 14),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Material(
              color: colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _openExternalLink(context, item.url!),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: colorScheme.primaryContainer.withValues(
                            alpha: 0.7,
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.link_rounded,
                          size: 18,
                          color: colorScheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.url!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Tap to open external link',
                              style: TextStyle(
                                fontSize: 11,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.open_in_new_rounded,
                        size: 16,
                        color: colorScheme.primary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _DetailGalleryCounter extends StatelessWidget {
  final int current;
  final int total;
  final bool enableBlur;

  const _DetailGalleryCounter({
    required this.current,
    required this.total,
    this.enableBlur = false,
  });

  @override
  Widget build(BuildContext context) {
    return FrostedSurface(
      enableBlur: enableBlur,
      blurSigma: 12.0,
      borderRadius: BorderRadius.circular(999),
      surfaceColor: Colors.black.withValues(alpha: enableBlur ? 0.50 : 0.7),
      borderColor: enableBlur ? Colors.white.withValues(alpha: 0.22) : null,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Text(
        '$current/$total',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _DetailGalleryButton extends StatelessWidget {
  final IconData icon;
  final bool enabled;
  final bool enableBlur;
  final VoidCallback onPressed;

  const _DetailGalleryButton({
    required this.icon,
    required this.enabled,
    this.enableBlur = false,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final activeBlur = enableBlur && enabled;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: FrostedSurface(
        enableBlur: activeBlur,
        blurSigma: 12.0,
        borderRadius: BorderRadius.circular(999),
        surfaceColor: Colors.black.withValues(alpha: activeBlur ? 0.45 : 0.65),
        borderColor: activeBlur ? Colors.white.withValues(alpha: 0.22) : null,
        child: Material(
          type: MaterialType.transparency,
          child: IconButton(
            onPressed: enabled ? onPressed : null,
            style: IconButton.styleFrom(
              backgroundColor: Colors.transparent,
              disabledBackgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              disabledForegroundColor: Colors.white38,
            ),
            icon: Icon(icon),
          ),
        ),
      ),
    );
  }
}

class FullscreenMediaViewer extends ConsumerStatefulWidget {
  final SavedItem item;
  final int initialIndex;

  const FullscreenMediaViewer({
    super.key,
    required this.item,
    this.initialIndex = 0,
  });

  @override
  ConsumerState<FullscreenMediaViewer> createState() =>
      _FullscreenMediaViewerState();
}

class _FullscreenMediaViewerState extends ConsumerState<FullscreenMediaViewer> {
  bool _isDownloading = false;
  late final ExtendedPageController _pageController;
  late int _currentIndex;
  late final List<String> _mediaUrls;

  @override
  void initState() {
    super.initState();
    if (widget.item.galleryImages.isNotEmpty) {
      _mediaUrls = widget.item.galleryImages;
    } else {
      final single =
          widget.item.playMediaUrl ??
          widget.item.fullImageUrl ??
          widget.item.displayImageUrl;
      _mediaUrls = single != null ? [single] : [];
    }

    _currentIndex = widget.initialIndex.clamp(
      0,
      _mediaUrls.isNotEmpty ? _mediaUrls.length - 1 : 0,
    );
    _pageController = ExtendedPageController(
      initialPage: _currentIndex,
      keepPage: false,
    );
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  String get _currentUrl =>
      _mediaUrls.isNotEmpty ? _mediaUrls[_currentIndex] : '';

  bool _isCurrentVideo(String url) {
    if (widget.item.galleryImages.isEmpty) {
      return widget.item.isVideo;
    }
    return SavedItem.isVideoUrl(url) ||
        url.toLowerCase().contains('format=mp4');
  }

  bool _isCurrentGif(String url) {
    if (widget.item.galleryImages.isEmpty) {
      return widget.item.isGif;
    }
    return SavedItem.isGifUrl(url) || url.toLowerCase().contains('format=gif');
  }

  Future<void> _handleDownloadTap() async {
    final current = _currentUrl;
    if (current.isEmpty) return;

    if (_isCurrentGif(current)) {
      final options = MediaStreamResolver.resolveGifDownloadOptions(
        item: widget.item,
        currentUrl: current,
        isGalleryItem: widget.item.galleryImages.isNotEmpty,
      );
      if (options.hasBoth) {
        _showGifDownloadDialog(options);
      } else if (options.hasMp4) {
        _downloadMedia(options.mp4Url!, kind: MediaDownloadKind.video);
      } else if (options.hasGif) {
        _downloadMedia(options.gifUrl!, kind: MediaDownloadKind.gif);
      } else {
        _downloadMedia(current, kind: MediaDownloadKind.image);
      }
    } else if (_isCurrentVideo(current)) {
      _downloadMedia(
        current,
        kind: MediaDownloadKind.video,
        fallbackUrl: widget.item.fallbackPlayMediaUrl,
      );
    } else {
      _downloadMedia(current, kind: MediaDownloadKind.image);
    }
  }

  void _showGifDownloadDialog(GifDownloadOptions options) {
    showFrostedModalBottomSheet(
      context: context,
      builder: (ctx) {
        return FrostedSheetContainer(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Text(
                      'Download GIF',
                      style: Theme.of(ctx).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (options.hasMp4)
                    ListTile(
                      leading: const Icon(Icons.videocam_rounded),
                      title: const Text('Save as MP4 Video'),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _downloadMedia(
                          options.mp4Url!,
                          kind: MediaDownloadKind.video,
                        );
                      },
                    ),
                  if (options.hasGif)
                    ListTile(
                      leading: const Icon(Icons.gif_box_rounded),
                      title: const Text('Save as GIF Image'),
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _downloadMedia(
                          options.gifUrl!,
                          kind: MediaDownloadKind.gif,
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _downloadMedia(
    String url, {
    required MediaDownloadKind kind,
    String? fallbackUrl,
  }) async {
    if (_isDownloading) return;
    setState(() => _isDownloading = true);

    final messenger = ScaffoldMessenger.maybeOf(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    try {
      final downloadService = ref.read(mediaDownloadServiceProvider);
      final result = await downloadService.downloadAndSave(
        item: widget.item,
        url: url,
        kind: kind,
        fallbackUrl: fallbackUrl,
      );

      if (result.alreadyInProgress) {
        if (messenger != null) {
          showAppSnackBarOnMessenger(
            messenger,
            message: 'Download already in progress',
            colorScheme: colorScheme,
            isDark: isDark,
          );
        }
        return;
      }

      if (result.cancelled) return;

      final audioSuffix = result.audioUnavailableNotice
          ? ' (video only — audio track unavailable)'
          : '';
      final message = result.savedToGallery
          ? 'Saved to gallery$audioSuffix'
          : 'Saved to ${result.savedPath}$audioSuffix';
      if (messenger != null) {
        showAppSnackBarOnMessenger(
          messenger,
          message: message,
          colorScheme: colorScheme,
          isDark: isDark,
        );
      }
    } catch (e) {
      if (messenger != null) {
        final rawMessage = e.toString();
        final cleanMessage = rawMessage.startsWith('Exception: ')
            ? rawMessage.substring('Exception: '.length)
            : rawMessage;
        showAppSnackBarOnMessenger(
          messenger,
          message: 'Failed to save: $cleanMessage',
          colorScheme: colorScheme,
          isDark: isDark,
          isError: true,
          duration: const Duration(seconds: 4),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isDownloading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final enableFrosted = watchFrostedEffects(ref);
    final isDesktop = ResponsiveLayout.isDesktop(context);

    final Widget content = _mediaUrls.isEmpty
        ? Scaffold(
            backgroundColor: Colors.black,
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
            ),
            body: const Center(
              child: Text(
                'No media available',
                style: TextStyle(color: Colors.white70),
              ),
            ),
          )
        : PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, result) {
              if (didPop) return;
              Navigator.of(context).pop(_currentIndex);
            },
            child: Scaffold(
              backgroundColor: Colors.black,
              extendBodyBehindAppBar: true,
              appBar: AppBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                scrolledUnderElevation: 0,
                surfaceTintColor: Colors.transparent,
                foregroundColor: Colors.white,
                flexibleSpace: enableFrosted
                    ? FrostedAppBarBackground(
                        enableBlur: true,
                        showBottomBorder: false,
                        surfaceColor: Colors.black,
                        darkAlpha: 0.45,
                        lightAlpha: 0.45,
                      )
                    : DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.45),
                        ),
                        child: const SizedBox.expand(),
                      ),
                leading: BackButton(
                  onPressed: () => Navigator.of(context).pop(_currentIndex),
                ),
                title: _mediaUrls.length > 1
                    ? Text(
                        '${_currentIndex + 1} / ${_mediaUrls.length}',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      )
                    : null,
                actions: [
                  if (_isDownloading)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    )
                  else
                    IconButton(
                      icon: const Icon(Icons.download_rounded),
                      tooltip: 'Download media',
                      onPressed: _handleDownloadTap,
                    ),
                  const SizedBox(width: 4),
                ],
              ),
              body: Stack(
                children: [
                  ExtendedImageGesturePageView.builder(
                    controller: _pageController,
                    itemCount: _mediaUrls.length,
                    onPageChanged: (index) =>
                        setState(() => _currentIndex = index),
                    itemBuilder: (context, index) {
                      final url = _mediaUrls[index];
                      final isVid = _isCurrentVideo(url);
                      final isG = _isCurrentGif(url);

                      if (isVid || isG) {
                        return Center(
                          child: MediaVideoPlayer(
                            videoUrl: url,
                            fallbackUrl: widget.item.fallbackPlayMediaUrl,
                            isGif: isG,
                            autoPlay: true,
                          ),
                        );
                      }

                      return ExtendedImage.network(
                        url,
                        fit: BoxFit.contain,
                        mode: ExtendedImageMode.gesture,
                        cache: true,
                        printError: false,
                        loadStateChanged: (state) {
                          if (state.extendedImageLoadState ==
                              LoadState.loading) {
                            return const Center(
                              child: SizedBox(
                                width: 36,
                                height: 36,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.white,
                                ),
                              ),
                            );
                          }
                          if (state.extendedImageLoadState ==
                              LoadState.failed) {
                            return const Center(
                              child: Icon(
                                Icons.broken_image_rounded,
                                size: 64,
                                color: Colors.white70,
                              ),
                            );
                          }
                          return null;
                        },
                        initGestureConfigHandler: (state) {
                          return GestureConfig(
                            minScale: 0.9,
                            animationMinScale: 0.7,
                            maxScale: 4.0,
                            animationMaxScale: 4.5,
                            speed: 1.0,
                            inertialSpeed: 100.0,
                            initialScale: 1.0,
                            inPageView: true,
                          );
                        },
                      );
                    },
                  ),

                  if (isDesktop && _mediaUrls.length > 1) ...[
                    Positioned(
                      left: 16,
                      top: 0,
                      bottom: 0,
                      child: Center(
                        child: _GalleryNavigationButton(
                          icon: Icons.chevron_left_rounded,
                          tooltip: 'Previous media',
                          enableBlur: enableFrosted,
                          onPressed: _currentIndex == 0
                              ? null
                              : () => _pageController.previousPage(
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOut,
                                ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: 16,
                      top: 0,
                      bottom: 0,
                      child: Center(
                        child: _GalleryNavigationButton(
                          icon: Icons.chevron_right_rounded,
                          tooltip: 'Next media',
                          enableBlur: enableFrosted,
                          onPressed: _currentIndex == _mediaUrls.length - 1
                              ? null
                              : () => _pageController.nextPage(
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOut,
                                ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );

    return CallbackShortcuts(
      bindings: isDesktop
          ? {
              const SingleActivator(
                LogicalKeyboardKey.escape,
                includeRepeats: false,
              ): () {
                if (ModalRoute.of(context)?.isCurrent ?? false) {
                  Navigator.of(context)
                      .maybePop(_mediaUrls.isEmpty ? null : _currentIndex);
                }
              },
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
                if (_mediaUrls.length <= 1 ||
                    !_pageController.hasClients ||
                    _currentIndex <= 0) {
                  return;
                }
                _pageController.previousPage(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                );
              },
              const SingleActivator(LogicalKeyboardKey.arrowRight): () {
                if (_mediaUrls.length <= 1 ||
                    !_pageController.hasClients ||
                    _currentIndex >= _mediaUrls.length - 1) {
                  return;
                }
                _pageController.nextPage(
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                );
              },
            }
          : const {},
      child: FocusScope(autofocus: true, child: content),
    );
  }
}

class _GalleryNavigationButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool enableBlur;
  final VoidCallback? onPressed;

  const _GalleryNavigationButton({
    required this.icon,
    required this.tooltip,
    this.enableBlur = false,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final activeBlur = enableBlur && onPressed != null;
    final fill = onPressed != null
        ? Colors.black.withValues(alpha: activeBlur ? 0.45 : 0.55)
        : Colors.black.withValues(alpha: 0.25);

    return FrostedSurface(
      enableBlur: activeBlur,
      blurSigma: 12.0,
      borderRadius: BorderRadius.circular(999),
      surfaceColor: fill,
      borderColor: activeBlur ? Colors.white.withValues(alpha: 0.22) : null,
      child: Material(
        type: MaterialType.transparency,
        child: IconButton(
          onPressed: onPressed,
          tooltip: tooltip,
          icon: Icon(icon, size: 34),
          color: Colors.white,
          disabledColor: Colors.white30,
          style: IconButton.styleFrom(
            backgroundColor: Colors.transparent,
            disabledBackgroundColor: Colors.transparent,
            padding: const EdgeInsets.all(10),
          ),
        ),
      ),
    );
  }
}
