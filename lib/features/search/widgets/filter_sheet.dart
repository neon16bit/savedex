import 'dart:async';

import 'package:drift/drift.dart' show TableUpdate, TableUpdateQuery;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:savedex/core/constants/constants.dart';
import 'package:savedex/core/providers/providers.dart';
import 'package:savedex/data/models/saved_item_model.dart';
import 'package:savedex/features/enrichment/enrichment_viewmodel.dart';
import 'package:savedex/features/search/search_viewmodel.dart';
import 'package:savedex/features/settings/settings_viewmodel.dart';
import 'package:savedex/shared/widgets/widgets.dart';

enum _CompactEntityCategory {
  subreddits('Subreddits'),
  authors('Authors'),
  flairs('Flairs');

  final String label;
  const _CompactEntityCategory(this.label);
}

abstract class FilterCardDragNotification extends Notification {
  const FilterCardDragNotification();
}

class FilterCardDragUpdateNotification extends FilterCardDragNotification {
  final double delta;
  const FilterCardDragUpdateNotification(this.delta);
}

class FilterCardDragEndNotification extends FilterCardDragNotification {
  final double velocity;
  const FilterCardDragEndNotification(this.velocity);
}

class FilterCardDragCancelNotification extends FilterCardDragNotification {
  const FilterCardDragCancelNotification();
}

class FilterSheet extends ConsumerStatefulWidget {
  final VoidCallback? onClose;
  final bool isFloatingCard;
  final bool isSidePanel;
  final FilterCriteria? scopedFilter;
  final ValueChanged<FilterCriteria>? onScopedFilterChanged;
  final int? scopedCollectionId;
  final String? scopedSubreddit;
  final String? scopedAuthor;

  const FilterSheet({
    super.key,
    this.onClose,
    this.isFloatingCard = false,
    this.isSidePanel = false,
    this.scopedFilter,
    this.onScopedFilterChanged,
    this.scopedCollectionId,
    this.scopedSubreddit,
    this.scopedAuthor,
  });

  bool get isScoped => scopedFilter != null && onScopedFilterChanged != null;
  bool get showSubredditsTab => scopedSubreddit == null;
  bool get showAuthorsTab => scopedAuthor == null;

  @override
  ConsumerState<FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends ConsumerState<FilterSheet> {
  static const int _kMaxFilterResults = 15;

  late _CompactEntityCategory _currentEntity;

  late final ScrollController _cardScrollController;
  late final TextEditingController _subSearchController;
  late final TextEditingController _authorSearchController;
  late final TextEditingController _flairSearchController;

  String _subSearchQuery = '';
  String _authorSearchQuery = '';
  String _flairSearchQuery = '';

  Timer? _searchDebounce;
  StreamSubscription? _dbUpdatesSub;
  Timer? _dbUpdateDebounce;

  List<(String, int)>? _subResults;
  bool _isLoadingSubs = false;
  String? _loadedSubQuery;

  List<(String, int)>? _authorResults;
  bool _isLoadingAuthors = false;
  String? _loadedAuthorQuery;

  List<(String, int)>? _flairResults;
  bool _isLoadingFlairs = false;
  String? _loadedFlairQuery;
  bool? _activeIsNsfw;

  bool? _computeEffectiveIsNsfw() {
    if (widget.isScoped) {
      return widget.scopedFilter!.isNsfw;
    }
    final filter = ref.read(searchFilterViewModelProvider);
    final hideNsfw = ref.read(settingsViewModelProvider).hideNsfwInFeed;
    return filter.isNsfw ?? (hideNsfw ? false : null);
  }

  @override
  void initState() {
    super.initState();
    _activeIsNsfw = _computeEffectiveIsNsfw();
    _currentEntity = widget.showSubredditsTab
        ? _CompactEntityCategory.subreddits
        : (widget.showAuthorsTab
              ? _CompactEntityCategory.authors
              : _CompactEntityCategory.flairs);
    _cardScrollController = ScrollController();
    _subSearchController = TextEditingController()
      ..addListener(_onSubSearchChanged);
    _authorSearchController = TextEditingController()
      ..addListener(_onAuthorSearchChanged);
    _flairSearchController = TextEditingController()
      ..addListener(_onFlairSearchChanged);

    _loadCurrentEntity();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_activeIsNsfw != null) {
        unawaited(
          ref
              .read(savedItemRepositoryProvider)
              .ensureSubredditsEnrichedInBackground(),
        );
        if (_activeIsNsfw == false) {
          _pruneSelectedSubredditsForSfw();
        }
      }
      final db = ref.read(databaseProvider);
      _dbUpdatesSub = db
          .tableUpdates(
            TableUpdateQuery.onAllTables([
              db.savedItemsTable,
              db.itemCollectionsTable,
              db.subredditsTable,
            ]),
          )
          .listen(_onDbTableUpdated);
    });
  }

  Future<void> _pruneSelectedSubredditsForSfw() async {
    if (!widget.showSubredditsTab) return;
    final currentFilter = widget.isScoped
        ? widget.scopedFilter!
        : ref.read(searchFilterViewModelProvider);
    final currentSubs = currentFilter.selectedSubreddits;
    if (currentSubs.isEmpty) return;

    final repo = ref.read(savedItemRepositoryProvider);
    final allowed = await repo.filterSfwSubreddits(currentSubs);
    if (!mounted || _activeIsNsfw != false) return;
    if (allowed.length == currentSubs.length) return;

    if (widget.isScoped) {
      final latest = widget.scopedFilter!;
      if (latest.selectedSubreddits.length == currentSubs.length &&
          latest.selectedSubreddits.containsAll(currentSubs)) {
        widget.onScopedFilterChanged!(
          latest.copyWith(selectedSubreddits: allowed),
        );
      }
    } else {
      final latest = ref.read(searchFilterViewModelProvider);
      if (latest.selectedSubreddits.length == currentSubs.length &&
          latest.selectedSubreddits.containsAll(currentSubs)) {
        ref
            .read(searchFilterViewModelProvider.notifier)
            .setSelectedSubreddits(allowed);
      }
    }
  }

  void _handleEffectiveNsfwChanged(bool? nextIsNsfw) {
    if (_activeIsNsfw == nextIsNsfw) return;
    _activeIsNsfw = nextIsNsfw;
    _subResults = null;
    _loadedSubQuery = null;
    _authorResults = null;
    _loadedAuthorQuery = null;
    _flairResults = null;
    _loadedFlairQuery = null;
    if (nextIsNsfw != null) {
      unawaited(
        ref
            .read(savedItemRepositoryProvider)
            .ensureSubredditsEnrichedInBackground(),
      );
      if (nextIsNsfw == false) {
        _pruneSelectedSubredditsForSfw();
      }
    }
    _loadCurrentEntity(force: true);
  }

  void _loadCurrentEntity({bool force = false, bool silent = false}) {
    switch (_currentEntity) {
      case _CompactEntityCategory.subreddits:
        if (widget.showSubredditsTab) {
          _loadSubreddits(force: force, silent: silent);
        }
        break;
      case _CompactEntityCategory.authors:
        if (widget.showAuthorsTab) {
          _loadAuthors(force: force, silent: silent);
        }
        break;
      case _CompactEntityCategory.flairs:
        _loadFlairs(force: force, silent: silent);
        break;
    }
  }

  void _onDbTableUpdated(Set<TableUpdate> updates) {
    if (!mounted) return;
    if (ref
        .read(savedItemRepositoryProvider)
        .shouldIgnoreSubredditTableUpdate(
          updates,
          effectiveIsNsfw: _activeIsNsfw,
        )) {
      return;
    }
    final isBackgroundEnriching =
        ref.read(enrichmentViewModelProvider).isRunning ||
        ref.read(archiveRecoveryStateProvider).isRunning;
    if (isBackgroundEnriching && (_dbUpdateDebounce?.isActive ?? false)) {
      return;
    }

    _dbUpdateDebounce?.cancel();
    final delay = isBackgroundEnriching
        ? const Duration(milliseconds: 3000)
        : const Duration(milliseconds: 600);

    _dbUpdateDebounce = Timer(delay, () {
      if (!mounted) return;
      _loadedSubQuery = null;
      _loadedAuthorQuery = null;
      _loadedFlairQuery = null;
      _loadCurrentEntity(force: true, silent: true);
      if (_activeIsNsfw == false) {
        _pruneSelectedSubredditsForSfw();
      }
    });
  }

  @override
  void didUpdateWidget(covariant FilterSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    final scopeChanged =
        oldWidget.scopedCollectionId != widget.scopedCollectionId ||
        oldWidget.scopedSubreddit != widget.scopedSubreddit ||
        oldWidget.scopedAuthor != widget.scopedAuthor;
    final nextScopedIsNsfw = widget.isScoped
        ? widget.scopedFilter!.isNsfw
        : null;
    if (scopeChanged) {
      if (widget.isScoped) {
        _activeIsNsfw = nextScopedIsNsfw;
      }
      _subResults = null;
      _loadedSubQuery = null;
      _authorResults = null;
      _loadedAuthorQuery = null;
      _flairResults = null;
      _loadedFlairQuery = null;

      if (_currentEntity == _CompactEntityCategory.subreddits &&
          !widget.showSubredditsTab) {
        _currentEntity = widget.showAuthorsTab
            ? _CompactEntityCategory.authors
            : _CompactEntityCategory.flairs;
      } else if (_currentEntity == _CompactEntityCategory.authors &&
          !widget.showAuthorsTab) {
        _currentEntity = widget.showSubredditsTab
            ? _CompactEntityCategory.subreddits
            : _CompactEntityCategory.flairs;
      }

      _loadCurrentEntity(force: true);
      if (_activeIsNsfw == false) {
        _pruneSelectedSubredditsForSfw();
      }
    } else if (widget.isScoped && nextScopedIsNsfw != _activeIsNsfw) {
      _handleEffectiveNsfwChanged(nextScopedIsNsfw);
    }
  }

  void _onSubSearchChanged() {
    final text = _subSearchController.text;
    if (text == _subSearchQuery) return;
    setState(() => _subSearchQuery = text);
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (mounted && _currentEntity == _CompactEntityCategory.subreddits) {
        _loadSubreddits(force: true);
      }
    });
  }

  void _onAuthorSearchChanged() {
    final text = _authorSearchController.text;
    if (text == _authorSearchQuery) return;
    setState(() => _authorSearchQuery = text);
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (mounted && _currentEntity == _CompactEntityCategory.authors) {
        _loadAuthors(force: true);
      }
    });
  }

  void _onFlairSearchChanged() {
    final text = _flairSearchController.text;
    if (text == _flairSearchQuery) return;
    setState(() => _flairSearchQuery = text);
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (mounted && _currentEntity == _CompactEntityCategory.flairs) {
        _loadFlairs(force: true);
      }
    });
  }

  Future<void> _loadSubreddits({
    bool force = false,
    bool silent = false,
  }) async {
    final query = _subSearchQuery.trim();
    final isNsfw = _activeIsNsfw;
    if (!force && _subResults != null && _loadedSubQuery == query) return;
    if (!silent || _subResults == null) {
      setState(() => _isLoadingSubs = true);
    }
    try {
      final repo = ref.read(savedItemRepositoryProvider);
      final results = await repo.searchSubredditsWithCounts(
        query: query,
        limit: _kMaxFilterResults,
        collectionId: widget.scopedCollectionId,
        author: widget.scopedAuthor,
        isNsfw: isNsfw,
      );
      if (!mounted ||
          _subSearchQuery.trim() != query ||
          _activeIsNsfw != isNsfw) {
        return;
      }
      setState(() {
        _subResults = results;
        _loadedSubQuery = query;
        _isLoadingSubs = false;
      });
    } catch (_) {
      if (!mounted ||
          _subSearchQuery.trim() != query ||
          _activeIsNsfw != isNsfw) {
        return;
      }
      setState(() => _isLoadingSubs = false);
    }
  }

  Future<void> _loadAuthors({bool force = false, bool silent = false}) async {
    final query = _authorSearchQuery.trim();
    final isNsfw = _activeIsNsfw;
    if (!force && _authorResults != null && _loadedAuthorQuery == query) return;
    if (!silent || _authorResults == null) {
      setState(() => _isLoadingAuthors = true);
    }
    try {
      final repo = ref.read(savedItemRepositoryProvider);
      final results = await repo.searchAuthorsWithCounts(
        query: query,
        limit: _kMaxFilterResults,
        collectionId: widget.scopedCollectionId,
        subreddit: widget.scopedSubreddit,
        isNsfw: isNsfw,
      );
      if (!mounted ||
          _authorSearchQuery.trim() != query ||
          _activeIsNsfw != isNsfw) {
        return;
      }
      setState(() {
        _authorResults = results;
        _loadedAuthorQuery = query;
        _isLoadingAuthors = false;
      });
    } catch (_) {
      if (!mounted ||
          _authorSearchQuery.trim() != query ||
          _activeIsNsfw != isNsfw) {
        return;
      }
      setState(() => _isLoadingAuthors = false);
    }
  }

  Future<void> _loadFlairs({bool force = false, bool silent = false}) async {
    final query = _flairSearchQuery.trim();
    final isNsfw = _activeIsNsfw;
    if (!force && _flairResults != null && _loadedFlairQuery == query) return;
    if (!silent || _flairResults == null) {
      setState(() => _isLoadingFlairs = true);
    }
    try {
      final repo = ref.read(savedItemRepositoryProvider);
      final results = await repo.searchFlairsWithCounts(
        query: query,
        limit: _kMaxFilterResults,
        collectionId: widget.scopedCollectionId,
        subreddit: widget.scopedSubreddit,
        author: widget.scopedAuthor,
        isNsfw: isNsfw,
      );
      if (!mounted ||
          _flairSearchQuery.trim() != query ||
          _activeIsNsfw != isNsfw) {
        return;
      }
      setState(() {
        _flairResults = results;
        _loadedFlairQuery = query;
        _isLoadingFlairs = false;
      });
    } catch (_) {
      if (!mounted ||
          _flairSearchQuery.trim() != query ||
          _activeIsNsfw != isNsfw) {
        return;
      }
      setState(() => _isLoadingFlairs = false);
    }
  }

  void _selectEntity(_CompactEntityCategory cat) {
    if (_currentEntity == cat) return;
    setState(() {
      _currentEntity = cat;
    });
    _loadCurrentEntity();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _dbUpdateDebounce?.cancel();
    _dbUpdatesSub?.cancel();
    _cardScrollController.dispose();
    _subSearchController.removeListener(_onSubSearchChanged);
    _subSearchController.dispose();
    _authorSearchController.removeListener(_onAuthorSearchChanged);
    _authorSearchController.dispose();
    _flairSearchController.removeListener(_onFlairSearchChanged);
    _flairSearchController.dispose();
    super.dispose();
  }

  void _triggerClose() {
    HapticFeedback.lightImpact();
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      Navigator.pop(context);
    }
  }

  void _onVerticalDragStart(DragStartDetails details) {
    if (widget.isFloatingCard && !widget.isSidePanel) {
      const FilterCardDragCancelNotification().dispatch(context);
    }
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (widget.isFloatingCard && !widget.isSidePanel) {
      FilterCardDragUpdateNotification(details.primaryDelta ?? 0.0)
          .dispatch(context);
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (widget.isFloatingCard && !widget.isSidePanel) {
      FilterCardDragEndNotification(details.primaryVelocity ?? 0.0)
          .dispatch(context);
    }
  }

  void _onVerticalDragCancel() {
    if (widget.isFloatingCard && !widget.isSidePanel) {
      const FilterCardDragCancelNotification().dispatch(context);
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (!widget.isFloatingCard || widget.isSidePanel) return false;

    if (notification is ScrollStartNotification) {
      const FilterCardDragCancelNotification().dispatch(context);
    } else if (notification is OverscrollNotification) {
      if (notification.overscroll < 0) {
        // Downward pull
        FilterCardDragUpdateNotification(notification.overscroll.abs())
            .dispatch(context);
      }
    } else if (notification is ScrollUpdateNotification) {
      if (notification.scrollDelta != null && notification.scrollDelta! > 0) {
        // upward drag
        FilterCardDragUpdateNotification(-notification.scrollDelta!)
            .dispatch(context);
      }
    } else if (notification is ScrollEndNotification) {
      final velocity = notification.dragDetails?.primaryVelocity ?? 0.0;
      FilterCardDragEndNotification(velocity).dispatch(context);
    }
    return false;
  }

  Widget _buildEmptyStateOrLoading({required Widget child}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: _onVerticalDragStart,
      onVerticalDragUpdate: _onVerticalDragUpdate,
      onVerticalDragEnd: _onVerticalDragEnd,
      onVerticalDragCancel: _onVerticalDragCancel,
      child: child,
    );
  }

  void _setItemType(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    ItemType? type,
  ) {
    if (widget.isScoped) {
      widget.onScopedFilterChanged!(
        filter.copyWith(itemType: type, clearItemType: type == null),
      );
    } else {
      viewModel?.setItemType(type);
    }
  }

  void _toggleStarredOnly(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
  ) {
    if (widget.isScoped) {
      final clear = filter.isStarred != null;
      widget.onScopedFilterChanged!(
        filter.copyWith(isStarred: clear ? null : true, clearStarred: clear),
      );
    } else {
      viewModel?.toggleStarredOnly(filter.isStarred == null);
    }
  }

  void _toggleExcludeStarred(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
  ) {
    if (widget.isScoped) {
      final clear = filter.isStarred == false;
      widget.onScopedFilterChanged!(
        filter.copyWith(isStarred: clear ? null : false, clearStarred: clear),
      );
    } else {
      viewModel?.toggleExcludeStarred();
    }
  }

  void _toggleArchiveRecoveredOnly(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
  ) {
    if (widget.isScoped) {
      final clear = filter.isArchiveRecovered != null;
      widget.onScopedFilterChanged!(
        filter.copyWith(
          isArchiveRecovered: clear ? null : true,
          clearArchiveRecovered: clear,
        ),
      );
    } else {
      viewModel?.toggleArchiveRecoveredOnly(filter.isArchiveRecovered == null);
    }
  }

  void _toggleExcludeArchiveRecovered(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
  ) {
    if (widget.isScoped) {
      final clear = filter.isArchiveRecovered == false;
      widget.onScopedFilterChanged!(
        filter.copyWith(
          isArchiveRecovered: clear ? null : false,
          clearArchiveRecovered: clear,
        ),
      );
    } else {
      viewModel?.toggleExcludeArchiveRecovered();
    }
  }

  void _selectAllQuickFilters(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    bool hideNsfwInFeed,
  ) {
    if (widget.isScoped) {
      widget.onScopedFilterChanged!(
        filter.copyWith(
          clearItemType: true,
          clearStarred: true,
          clearArchiveRecovered: true,
          clearNsfw: true,
        ),
      );
    } else {
      if (hideNsfwInFeed) {
        ref
            .read(settingsViewModelProvider.notifier)
            .toggleHideNsfwInFeed(false);
      }
      viewModel?.clearQuickFilters();
    }
  }

  void _setNsfwFilter(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    bool hideNsfwInFeed,
    bool? isNsfw,
  ) {
    if (widget.isScoped) {
      widget.onScopedFilterChanged!(
        filter.copyWith(isNsfw: isNsfw, clearNsfw: isNsfw == null),
      );
    } else {
      if ((isNsfw == null || isNsfw == true) && hideNsfwInFeed) {
        ref
            .read(settingsViewModelProvider.notifier)
            .toggleHideNsfwInFeed(false);
      }
      viewModel?.setNsfwFilter(isNsfw);
    }
  }

  void _toggleMediaType(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    MediaType type,
  ) {
    if (widget.isScoped) {
      final excluded = Set<MediaType>.from(filter.excludedMediaTypes);
      if (excluded.contains(type)) {
        excluded.remove(type);
        widget.onScopedFilterChanged!(
          filter.copyWith(excludedMediaTypes: excluded),
        );
        return;
      }
      final updated = Set<MediaType>.from(filter.selectedMediaTypes);
      if (updated.contains(type)) {
        updated.remove(type);
      } else {
        updated.add(type);
      }
      widget.onScopedFilterChanged!(
        filter.copyWith(selectedMediaTypes: updated),
      );
    } else {
      viewModel?.toggleMediaType(type);
    }
  }

  void _toggleExcludeMediaType(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    MediaType type,
  ) {
    if (widget.isScoped) {
      final excluded = Set<MediaType>.from(filter.excludedMediaTypes);
      if (excluded.contains(type)) {
        excluded.remove(type);
        widget.onScopedFilterChanged!(
          filter.copyWith(excludedMediaTypes: excluded),
        );
        return;
      }
      final selected = Set<MediaType>.from(filter.selectedMediaTypes)
        ..remove(type);
      excluded.add(type);
      widget.onScopedFilterChanged!(
        filter.copyWith(
          selectedMediaTypes: selected,
          excludedMediaTypes: excluded,
        ),
      );
    } else {
      viewModel?.toggleExcludeMediaType(type);
    }
  }

  ({Set<String> selected, Set<String> excluded}) _applyStringToggle({
    required Set<String> selected,
    required Set<String> excluded,
    required String value,
    required bool caseInsensitive,
  }) {
    bool matches(String a, String b) =>
        caseInsensitive ? a.toLowerCase() == b.toLowerCase() : a == b;

    final nextExcluded = Set<String>.from(excluded);
    if (nextExcluded.any((s) => matches(s, value))) {
      nextExcluded.removeWhere((s) => matches(s, value));
      return (selected: Set<String>.from(selected), excluded: nextExcluded);
    }
    final nextSelected = Set<String>.from(selected);
    if (nextSelected.any((s) => matches(s, value))) {
      nextSelected.removeWhere((s) => matches(s, value));
    } else {
      nextSelected.add(value);
    }
    return (selected: nextSelected, excluded: nextExcluded);
  }

  ({Set<String> selected, Set<String> excluded}) _applyStringExclude({
    required Set<String> selected,
    required Set<String> excluded,
    required String value,
    required bool caseInsensitive,
  }) {
    bool matches(String a, String b) =>
        caseInsensitive ? a.toLowerCase() == b.toLowerCase() : a == b;

    final nextExcluded = Set<String>.from(excluded);
    if (nextExcluded.any((s) => matches(s, value))) {
      nextExcluded.removeWhere((s) => matches(s, value));
      return (selected: Set<String>.from(selected), excluded: nextExcluded);
    }
    final nextSelected = Set<String>.from(selected)
      ..removeWhere((s) => matches(s, value));
    nextExcluded.add(value);
    return (selected: nextSelected, excluded: nextExcluded);
  }

  void _toggleSubreddit(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    String subreddit,
  ) {
    if (widget.isScoped) {
      final res = _applyStringToggle(
        selected: filter.selectedSubreddits,
        excluded: filter.excludedSubreddits,
        value: subreddit,
        caseInsensitive: true,
      );
      widget.onScopedFilterChanged!(
        filter.copyWith(
          selectedSubreddits: res.selected,
          excludedSubreddits: res.excluded,
        ),
      );
    } else {
      viewModel?.toggleSubreddit(subreddit);
    }
  }

  void _toggleExcludeSubreddit(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    String subreddit,
  ) {
    if (widget.isScoped) {
      final res = _applyStringExclude(
        selected: filter.selectedSubreddits,
        excluded: filter.excludedSubreddits,
        value: subreddit,
        caseInsensitive: true,
      );
      widget.onScopedFilterChanged!(
        filter.copyWith(
          selectedSubreddits: res.selected,
          excludedSubreddits: res.excluded,
        ),
      );
    } else {
      viewModel?.toggleExcludeSubreddit(subreddit);
    }
  }

  void _toggleAuthor(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    String author,
  ) {
    if (widget.isScoped) {
      final res = _applyStringToggle(
        selected: filter.selectedAuthors,
        excluded: filter.excludedAuthors,
        value: author,
        caseInsensitive: true,
      );
      widget.onScopedFilterChanged!(
        filter.copyWith(
          selectedAuthors: res.selected,
          excludedAuthors: res.excluded,
        ),
      );
    } else {
      viewModel?.toggleAuthor(author);
    }
  }

  void _toggleExcludeAuthor(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    String author,
  ) {
    if (widget.isScoped) {
      final res = _applyStringExclude(
        selected: filter.selectedAuthors,
        excluded: filter.excludedAuthors,
        value: author,
        caseInsensitive: true,
      );
      widget.onScopedFilterChanged!(
        filter.copyWith(
          selectedAuthors: res.selected,
          excludedAuthors: res.excluded,
        ),
      );
    } else {
      viewModel?.toggleExcludeAuthor(author);
    }
  }

  void _toggleFlair(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    String flair,
  ) {
    if (widget.isScoped) {
      final res = _applyStringToggle(
        selected: filter.selectedFlairs,
        excluded: filter.excludedFlairs,
        value: flair,
        caseInsensitive: false,
      );
      widget.onScopedFilterChanged!(
        filter.copyWith(
          selectedFlairs: res.selected,
          excludedFlairs: res.excluded,
        ),
      );
    } else {
      viewModel?.toggleFlair(flair);
    }
  }

  void _toggleExcludeFlair(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    String flair,
  ) {
    if (widget.isScoped) {
      final res = _applyStringExclude(
        selected: filter.selectedFlairs,
        excluded: filter.excludedFlairs,
        value: flair,
        caseInsensitive: false,
      );
      widget.onScopedFilterChanged!(
        filter.copyWith(
          selectedFlairs: res.selected,
          excludedFlairs: res.excluded,
        ),
      );
    } else {
      viewModel?.toggleExcludeFlair(flair);
    }
  }

  void _resetFilters(FilterCriteria filter, SearchFilterViewModel? viewModel) {
    if (widget.isScoped) {
      widget.onScopedFilterChanged!(
        FilterCriteria(
          searchQuery: filter.searchQuery,
          sortOption: filter.sortOption,
          groupCommentsByPost: filter.groupCommentsByPost,
        ),
      );
    } else {
      viewModel?.clearNonSearchFilters();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isScoped) {
      ref.listen<bool?>(
        searchFilterViewModelProvider.select((f) => f.isNsfw),
        (_, _) => _handleEffectiveNsfwChanged(_computeEffectiveIsNsfw()),
      );
      ref.listen<bool>(
        settingsViewModelProvider.select((s) => s.hideNsfwInFeed),
        (_, _) => _handleEffectiveNsfwChanged(_computeEffectiveIsNsfw()),
      );
    }

    final filter = widget.isScoped
        ? widget.scopedFilter!
        : ref.watch(searchFilterViewModelProvider);
    final hideNsfwInFeed = widget.isScoped
        ? false
        : ref.watch(settingsViewModelProvider.select((s) => s.hideNsfwInFeed));
    final effectiveIsNsfw = widget.isScoped
        ? filter.isNsfw
        : (filter.isNsfw ?? (hideNsfwInFeed ? false : null));
    final viewModel = widget.isScoped
        ? null
        : ref.read(searchFilterViewModelProvider.notifier);

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    if (widget.isFloatingCard || widget.isSidePanel) {
      return _buildSheetBody(
        context,
        _cardScrollController,
        colorScheme,
        theme,
        viewModel,
        filter,
        hideNsfwInFeed,
        effectiveIsNsfw,
      );
    }

    return DraggableScrollableSheet(
      initialChildSize: 0.65,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      expand: false,
      builder: (context, scrollController) {
        return _buildSheetBody(
          context,
          scrollController,
          colorScheme,
          theme,
          viewModel,
          filter,
          hideNsfwInFeed,
          effectiveIsNsfw,
        );
      },
    );
  }

  Widget _buildSheetBody(
    BuildContext context,
    ScrollController scrollController,
    ColorScheme colorScheme,
    ThemeData theme,
    SearchFilterViewModel? viewModel,
    FilterCriteria filter,
    bool hideNsfwInFeed,
    bool? effectiveIsNsfw,
  ) {
    final isFloating = widget.isFloatingCard;
    final isSidePanel = widget.isSidePanel;
    final isAllSelected =
        filter.itemType == null &&
        filter.isStarred == null &&
        filter.isArchiveRecovered == null &&
        effectiveIsNsfw == null;

    final quickAndMediaFilters = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 5,
                children: [
                  _buildCompactChoiceChip(
                    label: 'All',
                    isSelected: isAllSelected,
                    onSelected: () => _selectAllQuickFilters(
                      filter,
                      viewModel,
                      hideNsfwInFeed,
                    ),
                    colorScheme: colorScheme,
                  ),
                  _buildCompactChoiceChip(
                    label: 'Posts',
                    isSelected: filter.itemType == ItemType.post,
                    onSelected: () => _setItemType(
                      filter,
                      viewModel,
                      filter.itemType == ItemType.post ? null : ItemType.post,
                    ),
                    colorScheme: colorScheme,
                  ),
                  _buildCompactChoiceChip(
                    label: 'Comments',
                    isSelected: filter.itemType == ItemType.comment,
                    onSelected: () => _setItemType(
                      filter,
                      viewModel,
                      filter.itemType == ItemType.comment
                          ? null
                          : ItemType.comment,
                    ),
                    colorScheme: colorScheme,
                  ),
                  _buildCompactChoiceChip(
                    label: 'Starred',
                    isSelected: filter.isStarred == true,
                    isExcluded: filter.isStarred == false,
                    onSelected: () => _toggleStarredOnly(filter, viewModel),
                    onExcluded: () => _toggleExcludeStarred(filter, viewModel),
                    colorScheme: colorScheme,
                  ),
                  _buildCompactChoiceChip(
                    label: 'NSFW',
                    isSelected: effectiveIsNsfw == true,
                    onSelected: () => _setNsfwFilter(
                      filter,
                      viewModel,
                      hideNsfwInFeed,
                      effectiveIsNsfw == true ? null : true,
                    ),
                    colorScheme: colorScheme,
                  ),
                  _buildCompactChoiceChip(
                    label: 'SFW',
                    isSelected: effectiveIsNsfw == false,
                    onSelected: () => _setNsfwFilter(
                      filter,
                      viewModel,
                      hideNsfwInFeed,
                      effectiveIsNsfw == false ? null : false,
                    ),
                    colorScheme: colorScheme,
                  ),
                  _buildCompactChoiceChip(
                    label: 'Archived',
                    isSelected: filter.isArchiveRecovered == true,
                    isExcluded: filter.isArchiveRecovered == false,
                    onSelected: () =>
                        _toggleArchiveRecoveredOnly(filter, viewModel),
                    onExcluded: () =>
                        _toggleExcludeArchiveRecovered(filter, viewModel),
                    colorScheme: colorScheme,
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Divider(
          height: 1,
          color: colorScheme.outlineVariant.withValues(alpha: 0.25),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 5,
                children:
                    [
                      (MediaType.image, 'Images'),
                      (MediaType.video, 'Videos'),
                      (MediaType.gallery, 'Galleries'),
                      (MediaType.text, 'Text'),
                      (MediaType.link, 'Links'),
                      (MediaType.gif, 'GIFs'),
                    ].map((opt) {
                      final isSelected = filter.selectedMediaTypes.contains(
                        opt.$1,
                      );
                      final isExcluded = filter.excludedMediaTypes.contains(
                        opt.$1,
                      );
                      return _buildCompactChoiceChip(
                        label: opt.$2,
                        isSelected: isSelected,
                        isExcluded: isExcluded,
                        onSelected: () =>
                            _toggleMediaType(filter, viewModel, opt.$1),
                        onExcluded: () =>
                            _toggleExcludeMediaType(filter, viewModel, opt.$1),
                        colorScheme: colorScheme,
                      );
                    }).toList(),
              ),
            ],
          ),
        ),
      ],
    );

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onVerticalDragStart: _onVerticalDragStart,
          onVerticalDragUpdate: _onVerticalDragUpdate,
          onVerticalDragEnd: _onVerticalDragEnd,
          onVerticalDragCancel: _onVerticalDragCancel,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isSidePanel)
                // drag pill handle
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Container(
                      width: 40,
                      height: 4.5,
                      decoration: BoxDecoration(
                        color: colorScheme.outlineVariant.withValues(
                          alpha: 0.7,
                        ),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ),

              Padding(
                padding: isSidePanel
                    ? const EdgeInsets.fromLTRB(16, 12, 10, 8)
                    : const EdgeInsets.fromLTRB(14, 2, 10, 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.tune_rounded,
                      size: 16,
                      color: colorScheme.primary,
                    ),
                    const SizedBox(width: 7),
                    Text(
                      'Filters',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                      ),
                    ),

                    const Spacer(),
                    if (filter.hasActiveNonSearchFilters)
                      TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: colorScheme.error,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () {
                          HapticFeedback.lightImpact();
                          _resetFilters(filter, viewModel);
                        },
                        child: const Text(
                          'Reset',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.all(4),
                      constraints: const BoxConstraints(),
                      onPressed: _triggerClose,
                    ),
                  ],
                ),
              ),
              if (isSidePanel)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (MediaQuery.sizeOf(context).height * 0.40).clamp(
                      130.0,
                      300.0,
                    ),
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    child: quickAndMediaFilters,
                  ),
                )
              else
                quickAndMediaFilters,

              const SizedBox(height: 8),
              Divider(
                height: 1,
                color: colorScheme.outlineVariant.withValues(alpha: 0.25),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
                child: Row(
                  children: [
                    if (widget.showSubredditsTab) ...[
                      _buildEntityTab(
                        label: 'Subreddits',
                        count:
                            filter.selectedSubreddits.length +
                            filter.excludedSubreddits.length,
                        isExclusionOnly:
                            filter.selectedSubreddits.isEmpty &&
                            filter.excludedSubreddits.isNotEmpty,
                        isSelected:
                            _currentEntity == _CompactEntityCategory.subreddits,
                        onTap: () =>
                            _selectEntity(_CompactEntityCategory.subreddits),
                        colorScheme: colorScheme,
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (widget.showAuthorsTab) ...[
                      _buildEntityTab(
                        label: 'Authors',
                        count:
                            filter.selectedAuthors.length +
                            filter.excludedAuthors.length,
                        isExclusionOnly:
                            filter.selectedAuthors.isEmpty &&
                            filter.excludedAuthors.isNotEmpty,
                        isSelected:
                            _currentEntity == _CompactEntityCategory.authors,
                        onTap: () =>
                            _selectEntity(_CompactEntityCategory.authors),
                        colorScheme: colorScheme,
                      ),
                      const SizedBox(width: 6),
                    ],
                    _buildEntityTab(
                      label: 'Flairs',
                      count:
                          filter.selectedFlairs.length +
                          filter.excludedFlairs.length,
                      isExclusionOnly:
                          filter.selectedFlairs.isEmpty &&
                          filter.excludedFlairs.isNotEmpty,
                      isSelected:
                          _currentEntity == _CompactEntityCategory.flairs,
                      onTap: () => _selectEntity(_CompactEntityCategory.flairs),
                      colorScheme: colorScheme,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        // search bar current entity
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: _buildEntitySearchBar(colorScheme),
        ),

        // scrollable chip result
        Expanded(
          child: _buildEntityChipList(
            filter,
            viewModel,
            colorScheme,
            scrollController,
          ),
        ),
        SafeArea(
          top: false,
          bottom: !isFloating && !isSidePanel,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
            child: Text(
              theme.platform == TargetPlatform.windows ||
                      theme.platform == TargetPlatform.macOS ||
                      theme.platform == TargetPlatform.linux
                  ? 'Right-click or hold a chip to exclude'
                  : 'Hold a chip to exclude',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 10.5,
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
              ),
            ),
          ),
        ),
      ],
    );

    if (isSidePanel) {
      return body;
    }

    if (isFloating) {
      return Container(
        decoration: BoxDecoration(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(24),
        ),
        child: body,
      );
    }

    return FrostedSheetContainer(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: body,
    );
  }

  Widget _buildEntitySearchBar(ColorScheme colorScheme) {
    final TextEditingController controller;
    final String hintText;
    final String query;

    switch (_currentEntity) {
      case _CompactEntityCategory.subreddits:
        controller = _subSearchController;
        hintText = 'Search subreddits...';
        query = _subSearchQuery;
        break;
      case _CompactEntityCategory.authors:
        controller = _authorSearchController;
        hintText = 'Search authors...';
        query = _authorSearchQuery;
        break;
      case _CompactEntityCategory.flairs:
        controller = _flairSearchController;
        hintText = 'Search flairs...';
        query = _flairSearchQuery;
        break;
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 32),
      child: TextField(
        controller: controller,
        style: const TextStyle(fontSize: 12),
        decoration: InputDecoration(
          hintText: hintText,
          hintStyle: TextStyle(
            fontSize: 11.5,
            color: colorScheme.onSurfaceVariant.withValues(alpha: 0.65),
          ),
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 15,
            color: colorScheme.primary,
          ),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 28,
            minHeight: 28,
          ),
          suffixIcon: query.isNotEmpty
              ? GestureDetector(
                  onTap: () {
                    HapticFeedback.lightImpact();
                    controller.clear();
                  },
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: colorScheme.onSurfaceVariant,
                  ),
                )
              : null,
          suffixIconConstraints: const BoxConstraints(
            minWidth: 26,
            minHeight: 26,
          ),
          isDense: true,
          filled: true,
          fillColor: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: BorderSide.none,
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 8,
            vertical: 6,
          ),
        ),
      ),
    );
  }

  Widget _buildEntityChipList(
    FilterCriteria filter,
    SearchFilterViewModel? viewModel,
    ColorScheme colorScheme,
    ScrollController scrollController,
  ) {
    switch (_currentEntity) {
      case _CompactEntityCategory.subreddits:
        final results = _subResults ?? const <(String, int)>[];
        final resultMap = {for (final s in results) s.$1.toLowerCase(): s};
        final selectedLowers = {
          for (final sel in filter.selectedSubreddits) sel.toLowerCase(),
        };
        final excludedLowers = {
          for (final exc in filter.excludedSubreddits) exc.toLowerCase(),
        };
        final displayList = <(String, int)>[
          for (final sel in filter.selectedSubreddits)
            resultMap[sel.toLowerCase()] ?? (sel, 0),
          for (final exc in filter.excludedSubreddits)
            if (!selectedLowers.contains(exc.toLowerCase()))
              resultMap[exc.toLowerCase()] ?? (exc, 0),
          for (final s in results)
            if (!selectedLowers.contains(s.$1.toLowerCase()) &&
                !excludedLowers.contains(s.$1.toLowerCase()))
              s,
        ];

        if (_isLoadingSubs && _subResults == null) {
          return _buildEmptyStateOrLoading(
            child: const Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        if (displayList.isEmpty) {
          return _buildEmptyStateOrLoading(
            child: Center(
              child: Text(
                _subSearchQuery.trim().isEmpty
                    ? 'No subreddits available.'
                    : 'No subreddits match "$_subSearchQuery"',
                style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          );
        }

        final listPhysics = widget.isFloatingCard
            ? const AlwaysScrollableScrollPhysics(
                parent: ClampingScrollPhysics(),
              )
            : const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              );

        return NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: ListView(
            controller: scrollController,
            physics: listPhysics,
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 5,
                children: displayList.map((s) {
                  final name = s.$1;
                  final count = s.$2;
                  final isSelected = selectedLowers.contains(
                    name.toLowerCase(),
                  );
                  final isExcluded = excludedLowers.contains(
                    name.toLowerCase(),
                  );
                  final label = count > 0
                      ? '${SavedItem.formatSubreddit(name)} ($count)'
                      : SavedItem.formatSubreddit(name);
                  return _buildEntityChip(
                    label: label,
                    isSelected: isSelected,
                    isExcluded: isExcluded,
                    onSelected: () => _toggleSubreddit(filter, viewModel, name),
                    onExcluded: () =>
                        _toggleExcludeSubreddit(filter, viewModel, name),
                    colorScheme: colorScheme,
                  );
                }).toList(),
              ),
            ],
          ),
        );

      case _CompactEntityCategory.authors:
        final results = _authorResults ?? const <(String, int)>[];
        final resultMap = {for (final a in results) a.$1.toLowerCase(): a};
        final selectedLowers = {
          for (final sel in filter.selectedAuthors) sel.toLowerCase(),
        };
        final excludedLowers = {
          for (final exc in filter.excludedAuthors) exc.toLowerCase(),
        };
        final displayList = <(String, int)>[
          for (final sel in filter.selectedAuthors)
            resultMap[sel.toLowerCase()] ?? (sel, 0),
          for (final exc in filter.excludedAuthors)
            if (!selectedLowers.contains(exc.toLowerCase()))
              resultMap[exc.toLowerCase()] ?? (exc, 0),
          for (final a in results)
            if (!selectedLowers.contains(a.$1.toLowerCase()) &&
                !excludedLowers.contains(a.$1.toLowerCase()))
              a,
        ];

        if (_isLoadingAuthors && _authorResults == null) {
          return _buildEmptyStateOrLoading(
            child: const Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        if (displayList.isEmpty) {
          return _buildEmptyStateOrLoading(
            child: Center(
              child: Text(
                _authorSearchQuery.trim().isEmpty
                    ? 'No authors available.'
                    : 'No authors match "$_authorSearchQuery"',
                style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          );
        }

        final listPhysics = widget.isFloatingCard
            ? const AlwaysScrollableScrollPhysics(
                parent: ClampingScrollPhysics(),
              )
            : const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              );

        return NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: ListView(
            controller: scrollController,
            physics: listPhysics,
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 5,
                children: displayList.map((a) {
                  final name = a.$1;
                  final count = a.$2;
                  final isSelected = selectedLowers.contains(
                    name.toLowerCase(),
                  );
                  final isExcluded = excludedLowers.contains(
                    name.toLowerCase(),
                  );
                  final label = count > 0 ? 'u/$name ($count)' : 'u/$name';
                  return _buildEntityChip(
                    label: label,
                    isSelected: isSelected,
                    isExcluded: isExcluded,
                    onSelected: () => _toggleAuthor(filter, viewModel, name),
                    onExcluded: () =>
                        _toggleExcludeAuthor(filter, viewModel, name),
                    colorScheme: colorScheme,
                  );
                }).toList(),
              ),
            ],
          ),
        );

      case _CompactEntityCategory.flairs:
        final results = _flairResults ?? const <(String, int)>[];
        final resultMap = {for (final f in results) f.$1: f};
        final displayList = <(String, int)>[
          for (final sel in filter.selectedFlairs) resultMap[sel] ?? (sel, 0),
          for (final exc in filter.excludedFlairs)
            if (!filter.selectedFlairs.contains(exc))
              resultMap[exc] ?? (exc, 0),
          for (final f in results)
            if (!filter.selectedFlairs.contains(f.$1) &&
                !filter.excludedFlairs.contains(f.$1))
              f,
        ];

        if (_isLoadingFlairs && _flairResults == null) {
          return _buildEmptyStateOrLoading(
            child: const Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        if (displayList.isEmpty) {
          return _buildEmptyStateOrLoading(
            child: Center(
              child: Text(
                _flairSearchQuery.trim().isEmpty
                    ? 'No flairs available.'
                    : 'No flairs match "$_flairSearchQuery"',
                style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          );
        }

        final listPhysics = widget.isFloatingCard
            ? const AlwaysScrollableScrollPhysics(
                parent: ClampingScrollPhysics(),
              )
            : const AlwaysScrollableScrollPhysics(
                parent: BouncingScrollPhysics(),
              );

        return NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: ListView(
            controller: scrollController,
            physics: listPhysics,
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 5,
                children: displayList.map((f) {
                  final flair = f.$1;
                  final count = f.$2;
                  final isSelected = filter.selectedFlairs.contains(flair);
                  final isExcluded = filter.excludedFlairs.contains(flair);
                  final label = count > 0 ? '$flair ($count)' : flair;
                  return _buildEntityChip(
                    label: label,
                    isSelected: isSelected,
                    isExcluded: isExcluded,
                    onSelected: () => _toggleFlair(filter, viewModel, flair),
                    onExcluded: () =>
                        _toggleExcludeFlair(filter, viewModel, flair),
                    colorScheme: colorScheme,
                  );
                }).toList(),
              ),
            ],
          ),
        );
    }
  }

  Widget _buildFilterChip({
    required String label,
    required bool isSelected,
    bool isExcluded = false,
    required VoidCallback onSelected,
    VoidCallback? onExcluded,
    required ColorScheme colorScheme,
    required EdgeInsets padding,
    required double borderRadius,
    required Duration animationDuration,
  }) {
    final backgroundColor = isExcluded
        ? colorScheme.errorContainer
        : isSelected
        ? colorScheme.primary
        : colorScheme.surfaceContainerHighest.withValues(alpha: 0.35);
    final borderColor = isExcluded
        ? colorScheme.error.withValues(alpha: 0.45)
        : isSelected
        ? Colors.transparent
        : colorScheme.outlineVariant.withValues(alpha: 0.3);
    final foregroundColor = isExcluded
        ? colorScheme.onErrorContainer
        : isSelected
        ? colorScheme.onPrimary
        : colorScheme.onSurface;
    final active = isSelected || isExcluded;

    void handleExclude() {
      HapticFeedback.mediumImpact();
      onExcluded!();
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        onSelected();
      },
      onLongPress: onExcluded != null ? handleExclude : null,
      onSecondaryTap: onExcluded != null ? handleExclude : null,
      child: AnimatedContainer(
        duration: animationDuration,
        padding: padding,
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(color: borderColor, width: 0.9),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isExcluded) ...[
              Icon(Icons.block_rounded, size: 11, color: foregroundColor),
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: foregroundColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactChoiceChip({
    required String label,
    required bool isSelected,
    bool isExcluded = false,
    required VoidCallback onSelected,
    VoidCallback? onExcluded,
    required ColorScheme colorScheme,
  }) {
    return _buildFilterChip(
      label: label,
      isSelected: isSelected,
      isExcluded: isExcluded,
      onSelected: onSelected,
      onExcluded: onExcluded,
      colorScheme: colorScheme,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4.5),
      borderRadius: 9,
      animationDuration: const Duration(milliseconds: 150),
    );
  }

  Widget _buildEntityTab({
    required String label,
    required int count,
    bool isExclusionOnly = false,
    required bool isSelected,
    required VoidCallback onTap,
    required ColorScheme colorScheme,
  }) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
          decoration: BoxDecoration(
            color: isSelected
                ? colorScheme.primaryContainer.withValues(alpha: 0.65)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isSelected
                  ? colorScheme.primary.withValues(alpha: 0.35)
                  : Colors.transparent,
              width: 0.9,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: isSelected
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (count > 0) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 0.5,
                  ),
                  decoration: BoxDecoration(
                    color: isExclusionOnly
                        ? colorScheme.error
                        : colorScheme.primary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      color: isExclusionOnly
                          ? colorScheme.onError
                          : colorScheme.onPrimary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEntityChip({
    required String label,
    required bool isSelected,
    bool isExcluded = false,
    required VoidCallback onSelected,
    VoidCallback? onExcluded,
    required ColorScheme colorScheme,
  }) {
    return _buildFilterChip(
      label: label,
      isSelected: isSelected,
      isExcluded: isExcluded,
      onSelected: onSelected,
      onExcluded: onExcluded,
      colorScheme: colorScheme,
      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 4),
      borderRadius: 8,
      animationDuration: const Duration(milliseconds: 130),
    );
  }
}
