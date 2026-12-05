import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:savedex/core/constants/constants.dart';
import 'package:savedex/core/utils/date_formatter.dart';
import 'package:savedex/data/models/saved_item_model.dart';
import 'package:savedex/features/detail/item_detail_view.dart';
import 'package:savedex/features/library/scoped_feed_view.dart';
import 'package:savedex/features/saved/saved_viewmodel.dart';
import 'package:savedex/shared/widgets/widgets.dart';

class CommentCard extends ConsumerWidget {
  final SavedItem item;
  final bool isDesktopCard;

  const CommentCard({
    super.key,
    required this.item,
    this.isDesktopCard = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final cardRadius = BorderRadius.circular(16);

    final card = Material(
      color: isDesktopCard
          ? colorScheme.surfaceContainerLow
          : colorScheme.surface,
      clipBehavior: isDesktopCard ? Clip.antiAlias : Clip.none,
      shape: isDesktopCard
          ? RoundedRectangleBorder(
              borderRadius: cardRadius,
              side: BorderSide(
                color: colorScheme.outlineVariant.withValues(alpha: 0.30),
              ),
            )
          : null,
      child: InkWell(
        borderRadius: isDesktopCard ? cardRadius : null,
        onTap: () async {
          await Navigator.of(context).push(
            MaterialPageRoute(
              builder: (ctx) => ItemDetailView(itemId: item.id),
            ),
          );
          if (context.mounted) {
            ref.read(savedFeedPaginationProvider.notifier).refreshItem(item.id);
          }
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                isDesktopCard ? 14 : 10,
                16,
                isDesktopCard ? 8 : 4,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => ScopedFeedView.openSubreddit(
                                context,
                                item.subreddit,
                              ),
                              child: Text(
                                item.displaySubreddit,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.2,
                                  color: colorScheme.primary,
                                ),
                              ),
                            ),
                          ),
                          if (item.isArchiveRecovered) ...[
                            const SizedBox(width: 4),
                            const ArchiveRecoveredBadge(
                              variant: ArchiveBadgeVariant.icon,
                            ),
                          ],
                        ],
                      ),

                      if (item.isNsfw)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '•',
                              style: TextStyle(
                                fontSize: 11,
                                color: colorScheme.outlineVariant,
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Text(
                              'NSFW',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.2,
                                color: Colors.red,
                              ),
                            ),
                          ],
                        ),

                      if (item.enrichmentStatus == EnrichmentStatus.slugOnly)
                        const PendingMetadataBadge(),
                    ],
                  ),

                  const SizedBox(height: 6),

                  if ((item.author != null && item.author!.isNotEmpty) ||
                      item.createdAtUtc != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 2,
                        children: [
                          if (item.author != null && item.author!.isNotEmpty)
                            GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: item.author != '[deleted]'
                                  ? () => ScopedFeedView.openAuthor(
                                      context,
                                      item.author!,
                                    )
                                  : null,
                              child: Text(
                                'u/${item.author}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          if (item.createdAtUtc != null)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (item.author != null &&
                                    item.author!.isNotEmpty) ...[
                                  Text(
                                    '•',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: colorScheme.outlineVariant,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Text(
                                  DateFormatter.timeAgo(item.createdAtUtc),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),

                  () {
                    final contextTitle =
                        (item.parentPostTitle != null &&
                            item.parentPostTitle!.trim().isNotEmpty)
                        ? item.parentPostTitle!.trim()
                        : (item.title.trim().isNotEmpty
                              ? item.title.trim()
                              : null);

                    if (contextTitle == null) return const SizedBox.shrink();

                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Icon(
                            Icons.reply_rounded,
                            size: 14,
                            color: colorScheme.onSurfaceVariant.withValues(
                              alpha: 0.75,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              contextTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: colorScheme.onSurfaceVariant,
                                letterSpacing: -0.1,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }(),

                  if (item.body != null && item.body!.trim().isNotEmpty)
                    Text(
                      item.body!.trim(),
                      maxLines: 5,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        color: colorScheme.onSurface,
                      ),
                    )
                  else if (item.enrichmentStatus == EnrichmentStatus.slugOnly)
                    Text(
                      'Comment body will be downloaded during metadata sync.',
                      style: TextStyle(
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                        height: 1.4,
                        color: colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.7,
                        ),
                      ),
                    ),

                  const SizedBox(height: 6),

                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: CollectionBadgeRow(
                                  itemId: item.id,
                                  initialCollections: item.collections,
                                  leadingSpacing: false,
                                  maxBadges: 1,
                                ),
                              ),
                              NoteIndicatorBadge(
                                itemId: item.id,
                                initialNote: item.userNote,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ItemStarButton(item: item),
                            const SizedBox(width: 8),
                            ItemRedditButton(
                              permalink: item.fullPermalink,
                              color: colorScheme.onSurfaceVariant.withValues(
                                alpha: 0.6,
                              ),
                            ),
                            const SizedBox(width: 8),
                            ItemOptionsMenu(item: item),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (!isDesktopCard)
              Divider(
                height: 1,
                thickness: 0.8,
                color: colorScheme.outlineVariant.withValues(alpha: 0.2),
              ),
          ],
        ),
      ),
    );

    if (isDesktopCard) {
      return Padding(padding: const EdgeInsets.only(bottom: 12), child: card);
    }
    return card;
  }
}
