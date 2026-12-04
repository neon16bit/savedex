import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:savedex/core/constants/constants.dart';
import 'package:savedex/data/models/saved_item_model.dart';

final searchFilterViewModelProvider =
    NotifierProvider<SearchFilterViewModel, FilterCriteria>(() {
      return SearchFilterViewModel();
    });

class SearchFilterViewModel extends Notifier<FilterCriteria> {
  @override
  FilterCriteria build() {
    return const FilterCriteria();
  }

  void setSearchQuery(String? query) {
    if (query == null || query.trim().isEmpty) {
      state = state.copyWith(clearSearchQuery: true);
    } else {
      state = state.copyWith(searchQuery: query.trim());
    }
  }

  void toggleSubreddit(String subreddit) {
    final lower = subreddit.toLowerCase();
    final excluded = Set<String>.from(state.excludedSubreddits);
    if (excluded.any((s) => s.toLowerCase() == lower)) {
      excluded.removeWhere((s) => s.toLowerCase() == lower);
      state = state.copyWith(excludedSubreddits: excluded);
      return;
    }
    final updated = Set<String>.from(state.selectedSubreddits);
    final hadMatch = updated.any((s) => s.toLowerCase() == lower);
    if (hadMatch) {
      updated.removeWhere((s) => s.toLowerCase() == lower);
    } else {
      updated.add(subreddit);
    }
    state = state.copyWith(selectedSubreddits: updated);
  }

  void toggleExcludeSubreddit(String subreddit) {
    final lower = subreddit.toLowerCase();
    final excluded = Set<String>.from(state.excludedSubreddits);
    if (excluded.any((s) => s.toLowerCase() == lower)) {
      excluded.removeWhere((s) => s.toLowerCase() == lower);
      state = state.copyWith(excludedSubreddits: excluded);
      return;
    }
    final selected = Set<String>.from(state.selectedSubreddits)
      ..removeWhere((s) => s.toLowerCase() == lower);
    excluded.add(subreddit);
    state = state.copyWith(
      selectedSubreddits: selected,
      excludedSubreddits: excluded,
    );
  }

  void toggleAuthor(String author) {
    final lower = author.toLowerCase();
    final excluded = Set<String>.from(state.excludedAuthors);
    if (excluded.any((a) => a.toLowerCase() == lower)) {
      excluded.removeWhere((a) => a.toLowerCase() == lower);
      state = state.copyWith(excludedAuthors: excluded);
      return;
    }
    final updated = Set<String>.from(state.selectedAuthors);
    final hadMatch = updated.any((a) => a.toLowerCase() == lower);
    if (hadMatch) {
      updated.removeWhere((a) => a.toLowerCase() == lower);
    } else {
      updated.add(author);
    }
    state = state.copyWith(selectedAuthors: updated);
  }

  void toggleExcludeAuthor(String author) {
    final lower = author.toLowerCase();
    final excluded = Set<String>.from(state.excludedAuthors);
    if (excluded.any((a) => a.toLowerCase() == lower)) {
      excluded.removeWhere((a) => a.toLowerCase() == lower);
      state = state.copyWith(excludedAuthors: excluded);
      return;
    }
    final selected = Set<String>.from(state.selectedAuthors)
      ..removeWhere((a) => a.toLowerCase() == lower);
    excluded.add(author);
    state = state.copyWith(
      selectedAuthors: selected,
      excludedAuthors: excluded,
    );
  }

  void toggleFlair(String flair) {
    final excluded = Set<String>.from(state.excludedFlairs);
    if (excluded.contains(flair)) {
      excluded.remove(flair);
      state = state.copyWith(excludedFlairs: excluded);
      return;
    }
    final updated = Set<String>.from(state.selectedFlairs);
    if (updated.contains(flair)) {
      updated.remove(flair);
    } else {
      updated.add(flair);
    }
    state = state.copyWith(selectedFlairs: updated);
  }

  void toggleExcludeFlair(String flair) {
    final excluded = Set<String>.from(state.excludedFlairs);
    if (excluded.contains(flair)) {
      excluded.remove(flair);
      state = state.copyWith(excludedFlairs: excluded);
      return;
    }
    final selected = Set<String>.from(state.selectedFlairs)..remove(flair);
    excluded.add(flair);
    state = state.copyWith(selectedFlairs: selected, excludedFlairs: excluded);
  }

  void selectSingleSubreddit(String subreddit) {
    final lower = subreddit.toLowerCase();
    final excluded = Set<String>.from(state.excludedSubreddits)
      ..removeWhere((s) => s.toLowerCase() == lower);
    state = state.copyWith(
      selectedSubreddits: {subreddit},
      excludedSubreddits: excluded,
    );
  }

  void setSelectedSubreddits(Set<String> subreddits) {
    if (state.selectedSubreddits.length == subreddits.length &&
        state.selectedSubreddits.containsAll(subreddits)) {
      return;
    }
    state = state.copyWith(selectedSubreddits: subreddits);
  }

  void clearQuickFilters() {
    state = state.copyWith(
      clearItemType: true,
      clearStarred: true,
      clearArchiveRecovered: true,
      clearNsfw: true,
    );
  }

  void selectSingleAuthor(String author) {
    final lower = author.toLowerCase();
    final excluded = Set<String>.from(state.excludedAuthors)
      ..removeWhere((a) => a.toLowerCase() == lower);
    state = state.copyWith(
      selectedAuthors: {author},
      excludedAuthors: excluded,
    );
  }

  void selectSingleFlair(String flair) {
    final excluded = Set<String>.from(state.excludedFlairs)..remove(flair);
    state = state.copyWith(selectedFlairs: {flair}, excludedFlairs: excluded);
  }

  void setDateRange(DateTime? start, DateTime? end) {
    if (start == null && end == null) {
      state = state.copyWith(clearDateRange: true);
    } else {
      final adjustedEnd =
          (end != null &&
              end.hour == 0 &&
              end.minute == 0 &&
              end.second == 0 &&
              end.millisecond == 0)
          ? DateTime(end.year, end.month, end.day, 23, 59, 59, 999)
          : end;
      state = state.copyWith(dateRangeStart: start, dateRangeEnd: adjustedEnd);
    }
  }

  void clearDateRange() {
    state = state.copyWith(clearDateRange: true);
  }

  void toggleMediaType(MediaType type) {
    final excluded = Set<MediaType>.from(state.excludedMediaTypes);
    if (excluded.contains(type)) {
      excluded.remove(type);
      state = state.copyWith(excludedMediaTypes: excluded);
      return;
    }
    final updated = Set<MediaType>.from(state.selectedMediaTypes);
    if (updated.contains(type)) {
      updated.remove(type);
    } else {
      updated.add(type);
    }
    state = state.copyWith(selectedMediaTypes: updated);
  }

  void toggleExcludeMediaType(MediaType type) {
    final excluded = Set<MediaType>.from(state.excludedMediaTypes);
    if (excluded.contains(type)) {
      excluded.remove(type);
      state = state.copyWith(excludedMediaTypes: excluded);
      return;
    }
    final selected = Set<MediaType>.from(state.selectedMediaTypes)
      ..remove(type);
    excluded.add(type);
    state = state.copyWith(
      selectedMediaTypes: selected,
      excludedMediaTypes: excluded,
    );
  }

  void setItemType(ItemType? type) {
    if (type == null) {
      state = state.copyWith(clearItemType: true);
    } else {
      state = state.copyWith(itemType: type);
    }
  }

  void setNsfwFilter(bool? isNsfw) {
    if (isNsfw == null) {
      state = state.copyWith(clearNsfw: true);
    } else {
      state = state.copyWith(isNsfw: isNsfw);
    }
  }

  void toggleStarredOnly(bool starredOnly) {
    state = state.copyWith(
      isStarred: starredOnly ? true : null,
      clearStarred: !starredOnly,
    );
  }

  void toggleExcludeStarred() {
    if (state.isStarred == false) {
      state = state.copyWith(clearStarred: true);
    } else {
      state = state.copyWith(isStarred: false);
    }
  }

  void toggleArchiveRecoveredOnly(bool archiveRecoveredOnly) {
    state = state.copyWith(
      isArchiveRecovered: archiveRecoveredOnly ? true : null,
      clearArchiveRecovered: !archiveRecoveredOnly,
    );
  }

  void toggleExcludeArchiveRecovered() {
    if (state.isArchiveRecovered == false) {
      state = state.copyWith(clearArchiveRecovered: true);
    } else {
      state = state.copyWith(isArchiveRecovered: false);
    }
  }

  void toggleCollection(int collectionId) {
    final updated = Set<int>.from(state.selectedCollectionIds);
    if (updated.contains(collectionId)) {
      updated.remove(collectionId);
    } else {
      updated.add(collectionId);
    }
    state = state.copyWith(selectedCollectionIds: updated);
  }

  void setSortOption(SortOption sort) {
    state = state.copyWith(sortOption: sort);
  }

  void toggleGroupComments(bool group) {
    state = state.copyWith(groupCommentsByPost: group);
  }

  void clearNonSearchFilters() {
    state = FilterCriteria(
      searchQuery: state.searchQuery,
      sortOption: state.sortOption,
      groupCommentsByPost: state.groupCommentsByPost,
    );
  }

  void clearAllFilters() {
    state = FilterCriteria(
      sortOption: state.sortOption,
      groupCommentsByPost: state.groupCommentsByPost,
    );
  }
}
