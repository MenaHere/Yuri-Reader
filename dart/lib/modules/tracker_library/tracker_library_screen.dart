import 'package:flutter/material.dart';
import 'package:flutter_qjs/quickjs/ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:isar_community/isar.dart';
import 'package:yuri_reader/l10n/generated/app_localizations.dart';
import 'package:yuri_reader/main.dart';
import 'package:yuri_reader/models/manga.dart';
import 'package:yuri_reader/models/track.dart';
import 'package:yuri_reader/models/track_preference.dart';
import 'package:yuri_reader/models/track_search.dart';
import 'package:yuri_reader/modules/library/widgets/search_text_form_field.dart';
import 'package:yuri_reader/modules/main_view/providers/tv_mode_provider.dart';
import 'package:yuri_reader/modules/manga/detail/providers/track_state_providers.dart';
import 'package:yuri_reader/modules/more/settings/reader/providers/reader_state_provider.dart';
import 'package:yuri_reader/modules/tracker_library/tracker_library_section.dart';
import 'package:yuri_reader/modules/tracker_library/tracker_section_screen.dart';
import 'package:yuri_reader/providers/l10n_providers.dart';
import 'package:yuri_reader/repositories/tracker_library_cache_repository.dart';
import 'package:yuri_reader/services/trackers/local_tracker.dart';
import 'package:yuri_reader/utils/constant.dart';
import 'package:yuri_reader/utils/item_type_localization.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

class TrackerLibraryScreen extends ConsumerStatefulWidget {
  final String? presetInput;
  const TrackerLibraryScreen({required this.presetInput, super.key});

  @override
  ConsumerState<TrackerLibraryScreen> createState() =>
      _TrackerLibraryScreenState();
}

class _TrackerLibraryScreenState extends ConsumerState<TrackerLibraryScreen> {
  late final _textEditingController = TextEditingController();
  late String _query = "";
  late bool _isSearch = false;
  List<TrackLibrarySection> _sections = [];
  List<TrackPreference> _preferences = [];

  @override
  void dispose() {
    _textEditingController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = l10nLocalizations(context)!;
    final lastLocation = ref.watch(lastTrackerLibraryLocationStateProvider);
    final hideItems = ref.watch(hideItemsStateProvider);
    final animeOnly = ref.watch(animeOnlyTvModeProvider);
    final showManga = !animeOnly && !hideItems.contains("/MangaLibrary");
    final showAnime = !hideItems.contains("/AnimeLibrary");

    var trackerProvider =
        TrackerProviders.values.firstWhereOrNull(
          (t) => t.syncId == lastLocation.$1,
        ) ??
        TrackerProviders.myAnimeList;
    // The anime-only trackers have nothing to show with anime hidden.
    if (!showAnime &&
        showManga &&
        (trackerProvider == TrackerProviders.simkl ||
            trackerProvider == TrackerProviders.trakt)) {
      trackerProvider = TrackerProviders.myAnimeList;
    }
    final isSimklOrTrakt =
        trackerProvider.syncId == TrackerProviders.simkl.syncId ||
        trackerProvider.syncId == TrackerProviders.trakt.syncId;
    // A hidden media type must not be the one the library opens on.
    final itemType = isSimklOrTrakt
        ? ItemType.anime
        : !showManga && showAnime
        ? ItemType.anime
        : showManga && !showAnime
        ? ItemType.manga
        : (lastLocation.$2 ? ItemType.manga : ItemType.anime);
    _sections = switch (trackerProvider.syncId) {
      1 => _sectionsMAL(trackerProvider.syncId, itemType),
      2 => _sectionsAL(trackerProvider.syncId, itemType),
      3 => _sectionsKitsu(trackerProvider.syncId, itemType),
      4 => _sectionsSimkl(trackerProvider.syncId, itemType),
      5 => _sectionsTrakt(trackerProvider.syncId, itemType),
      6 => _sectionsLocal(context, trackerProvider.syncId, itemType),
      _ => [],
    };
    if (_isSearch && _query.isNotEmpty) {
      _sections.insert(
        0,
        TrackLibrarySection(
          name: "Search results",
          syncId: trackerProvider.syncId,
          func: _fetchSearch(trackerProvider.syncId, _query, itemType),
          itemType: itemType,
          isSearch: true,
          cache: trackerProvider.syncId != TrackerProviders.local.syncId,
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          (trackerProvider.syncId == TrackerProviders.simkl.syncId ||
                  trackerProvider.syncId == TrackerProviders.trakt.syncId)
              ? trackerProvider.name
              : "${trackerProvider.name} | ${itemType.localized(l10n)}",
        ),
        leading: !_isSearch ? null : Container(),
        actions: [
          _isSearch
              ? SeachFormTextField(
                  onFieldSubmitted: (submit) {
                    setState(() {
                      if (submit.isNotEmpty) {
                        _query = submit;
                      }
                    });
                  },
                  onChanged: (value) {},
                  onSuffixPressed: () {
                    _query = "";
                    _textEditingController.clear();
                    setState(() {});
                  },
                  onPressed: () {
                    setState(() {
                      _isSearch = false;
                      _query = "";
                      _textEditingController.clear();
                    });
                  },
                  controller: _textEditingController,
                )
              : IconButton(
                  splashRadius: 20,
                  onPressed: () {
                    setState(() {
                      _isSearch = true;
                    });
                  },
                  icon: Icon(Icons.search, color: Theme.of(context).hintColor),
                ),
          IconButton(
            splashRadius: 20,
            onPressed: () async => await _resetData(trackerProvider, itemType),
            icon: Icon(
              Icons.refresh_outlined,
              color: Theme.of(context).hintColor,
            ),
          ),
          IconButton(
            splashRadius: 20,
            onPressed: () {
              _openSwitchProviderDialog(
                l10n,
                showManga: showManga,
                showAnime: showAnime,
              );
            },
            icon: CircleAvatar(
              radius: 14,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: trackInfos(trackerProvider.syncId).$3,
                ),
                width: 60,
                height: 70,
                child: trackerIcon(trackerProvider.syncId),
              ),
            ),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 5),
        child: StreamBuilder(
          stream: isar.trackPreferences
              .filter()
              .syncIdIsNotNull()
              .anyOf([false, null], (q, e) => q.refreshingEqualTo(e))
              .watch(fireImmediately: true),
          builder: (context, snapshot) {
            _preferences = snapshot.hasData ? snapshot.data ?? [] : [];
            return _preferences.any((p) => p.syncId == trackerProvider.syncId)
                ? RefreshIndicator(
                    onRefresh: () async {
                      await _resetData(trackerProvider, itemType);
                    },
                    child: SuperListView.builder(
                      itemCount: _sections.length,
                      extentPrecalculationPolicy: SuperPrecalculationPolicy(),
                      itemBuilder: (context, index) {
                        final section = _sections[index];
                        return SizedBox(
                          height: 260,
                          child: TrackerSectionScreen(
                            key: ValueKey(section.name),
                            section: section,
                          ),
                        );
                      },
                    ),
                  )
                : Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [Text(l10n.track_library_not_logged)],
                      ),
                    ],
                  );
          },
        ),
      ),
    );
  }

  Future<void> _resetData(
    TrackerProviders trackerProvider,
    ItemType itemType,
  ) async {
    final temp = Track(
      syncId: trackerProvider.syncId,
      status: TrackStatus.completed,
    );
    await ref
        .read(
          trackStateProvider(
            track: temp,
            itemType: null,
            widgetRef: ref,
          ).notifier,
        )
        .checkRefresh();
    await trackerLibraryCacheRepository.deleteByPrefix(
      "${trackerProvider.syncId}-${itemType.name}-",
    );
    setState(() {});
  }

  /// One shelf per status, in the order the tracking sheet lists them.
  List<TrackLibrarySection> _sectionsLocal(
    BuildContext context,
    int syncId,
    ItemType itemType,
  ) {
    final local = ref.watch(
      localTrackerProvider(
        syncId: syncId,
        itemType: itemType,
        widgetRef: ref,
      ).notifier,
    );
    return [
      for (final status in localTrackStatuses(itemType != ItemType.anime))
        TrackLibrarySection(
          name: getTrackStatus(status, context),
          syncId: syncId,
          func: () async => local.byStatus(status),
          itemType: itemType,
          cache: false,
        ),
    ];
  }

  List<TrackLibrarySection> _sectionsTrakt(int syncId, ItemType itemType) {
    return [
      // Prioritize Series (anime) sections
      TrackLibrarySection(
        name: "Continue watching series",
        syncId: syncId,
        func: _fetchUserData(syncId, ItemType.anime),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Watchlist series",
        syncId: syncId,
        func: _fetchWatchlistData(syncId, ItemType.anime),
        itemType: ItemType.anime,
      ),
      // Movies sections
      TrackLibrarySection(
        name: "Continue watching movies",
        syncId: syncId,
        func: _fetchUserData(syncId, ItemType.manga),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Watchlist movies",
        syncId: syncId,
        func: _fetchWatchlistData(syncId, ItemType.manga),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Trending Series",
        syncId: syncId,
        func: _fetchGeneralData(syncId, ItemType.anime),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Trending Movies",
        syncId: syncId,
        func: _fetchGeneralData(syncId, ItemType.manga),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Popular Series",
        syncId: syncId,
        func: _fetchGeneralData(syncId, ItemType.anime, rankingType: "popular"),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Popular Movies",
        syncId: syncId,
        func: _fetchGeneralData(syncId, ItemType.manga, rankingType: "popular"),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Top Series (All Time)",
        syncId: syncId,
        func: _fetchGeneralData(
          syncId,
          ItemType.anime,
          rankingType: "favorited/all",
        ),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Top Movies (All Time)",
        syncId: syncId,
        func: _fetchGeneralData(
          syncId,
          ItemType.manga,
          rankingType: "favorited/all",
        ),
        itemType: ItemType.anime,
      ),
    ];
  }

  List<TrackLibrarySection> _sectionsSimkl(int syncId, ItemType itemType) {
    return [
      TrackLibrarySection(
        name: "Continue watching movies",
        syncId: syncId,
        func: _fetchUserData(syncId, ItemType.manga),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Continue watching series",
        syncId: syncId,
        func: _fetchUserData(syncId, ItemType.anime),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Trending Movies",
        syncId: syncId,
        func: _fetchGeneralData(syncId, ItemType.manga),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Trending Series",
        syncId: syncId,
        func: _fetchGeneralData(syncId, ItemType.anime),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Airing Series",
        syncId: syncId,
        func: _fetchGeneralData(syncId, ItemType.anime, rankingType: "airing"),
        itemType: ItemType.anime,
      ),
      TrackLibrarySection(
        name: "Top Series (All Time)",
        syncId: syncId,
        func: _fetchGeneralData(syncId, ItemType.anime, rankingType: "best"),
        itemType: ItemType.anime,
      ),
    ];
  }

  List<TrackLibrarySection> _sectionsMAL(int syncId, ItemType itemType) {
    return itemType == ItemType.anime
        ? [
            TrackLibrarySection(
              name: "Continue watching",
              syncId: syncId,
              func: _fetchUserData(syncId, ItemType.anime),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Airing Anime",
              syncId: syncId,
              func: _fetchGeneralData(syncId, ItemType.anime),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Popular Anime",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.anime,
                rankingType: "bypopularity",
              ),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Upcoming Anime",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.anime,
                rankingType: "upcoming",
              ),
              itemType: ItemType.anime,
            ),
          ]
        : [
            TrackLibrarySection(
              name: "Continue reading",
              syncId: syncId,
              func: _fetchUserData(syncId, ItemType.manga),
            ),
            TrackLibrarySection(
              name: "Popular Manga",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.manga,
                rankingType: "bypopularity",
              ),
            ),
            TrackLibrarySection(
              name: "Top Manga",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.manga,
                rankingType: "manga",
              ),
            ),
            TrackLibrarySection(
              name: "Top Manhwa",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.manga,
                rankingType: "manhwa",
              ),
            ),
            TrackLibrarySection(
              name: "Top Manhua",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.manga,
                rankingType: "manhua",
              ),
            ),
          ];
  }

  List<TrackLibrarySection> _sectionsKitsu(int syncId, ItemType itemType) {
    return itemType == ItemType.anime
        ? [
            TrackLibrarySection(
              name: "Continue watching",
              syncId: syncId,
              func: _fetchUserData(syncId, ItemType.anime),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Popular Anime",
              syncId: syncId,
              func: _fetchGeneralData(syncId, ItemType.anime),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Latest Anime",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.anime,
                rankingType: "-updatedAt",
              ),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Best Rated Anime",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.anime,
                rankingType: "-averageRating",
              ),
              itemType: ItemType.anime,
            ),
          ]
        : [
            TrackLibrarySection(
              name: "Continue reading",
              syncId: syncId,
              func: _fetchUserData(syncId, ItemType.manga),
            ),
            TrackLibrarySection(
              name: "Popular Manga",
              syncId: syncId,
              func: _fetchGeneralData(syncId, ItemType.manga),
            ),
            TrackLibrarySection(
              name: "Latest Manga",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.manga,
                rankingType: "-updatedAt",
              ),
            ),
            TrackLibrarySection(
              name: "Best Rated Manga",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.manga,
                rankingType: "-averageRating",
              ),
            ),
          ];
  }

  List<TrackLibrarySection> _sectionsAL(int syncId, ItemType itemType) {
    return itemType == ItemType.anime
        ? [
            TrackLibrarySection(
              name: "Continue watching",
              syncId: syncId,
              func: _fetchUserData(syncId, ItemType.anime),
              itemType: ItemType.anime,
            ),
            // Backlog: Plan to watch
            TrackLibrarySection(
              name: "Plan to watch",
              syncId: syncId,
              func: _fetchPlanningData(syncId, ItemType.anime),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Upcoming Anime",
              syncId: syncId,
              func: _fetchGeneralData(syncId, ItemType.anime),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Popular Anime",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.anime,
                rankingType: "sort: POPULARITY_DESC",
              ),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Trending Anime",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.anime,
                rankingType: "sort: TRENDING_DESC",
              ),
              itemType: ItemType.anime,
            ),
            TrackLibrarySection(
              name: "Latest Anime",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.anime,
                rankingType:
                    "sort: [UPDATED_AT_DESC, POPULARITY_DESC], status: RELEASING",
              ),
              itemType: ItemType.anime,
            ),
          ]
        : [
            TrackLibrarySection(
              name: "Continue reading",
              syncId: syncId,
              func: _fetchUserData(syncId, ItemType.manga),
            ),
            // Backlog: Plan to read
            TrackLibrarySection(
              name: "Plan to read",
              syncId: syncId,
              func: _fetchPlanningData(syncId, ItemType.manga),
            ),
            TrackLibrarySection(
              name: "Upcoming Manga",
              syncId: syncId,
              func: _fetchGeneralData(syncId, ItemType.manga),
            ),
            TrackLibrarySection(
              name: "Popular Manga",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.manga,
                rankingType: "sort: POPULARITY_DESC",
              ),
            ),
            TrackLibrarySection(
              name: "Trending Manga",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.manga,
                rankingType: "sort: TRENDING_DESC",
              ),
            ),
            TrackLibrarySection(
              name: "Latest Manga",
              syncId: syncId,
              func: _fetchGeneralData(
                syncId,
                ItemType.manga,
                rankingType:
                    "sort: [UPDATED_AT_DESC, POPULARITY_DESC], status: RELEASING",
              ),
            ),
          ];
  }

  Future<List<TrackSearch>?> Function() _fetchSearch(
    int syncId,
    String query,
    ItemType itemType,
  ) {
    return () async => await ref
        .read(
          trackStateProvider(
            track: Track(syncId: syncId, status: TrackStatus.completed),
            itemType: itemType,
            widgetRef: ref,
          ).notifier,
        )
        .search(query);
  }

  Future<List<TrackSearch>?> Function() _fetchGeneralData(
    int syncId,
    ItemType itemType, {
    String? rankingType,
  }) {
    return () async => await ref
        .read(
          trackStateProvider(
            track: Track(syncId: syncId, status: TrackStatus.completed),
            itemType: itemType,
            widgetRef: ref,
          ).notifier,
        )
        .fetchGeneralData(rankingType: rankingType);
  }

  Future<List<TrackSearch>?> Function() _fetchUserData(
    int syncId,
    ItemType itemType,
  ) {
    return () async => await ref
        .read(
          trackStateProvider(
            track: Track(syncId: syncId, status: TrackStatus.completed),
            itemType: itemType,
            widgetRef: ref,
          ).notifier,
        )
        .fetchUserData();
  }

  Future<List<TrackSearch>?> Function() _fetchPlanningData(
    int syncId,
    ItemType itemType,
  ) {
    return () async => await ref
        .read(
          trackStateProvider(
            track: Track(syncId: syncId, status: TrackStatus.completed),
            itemType: itemType,
            widgetRef: ref,
          ).notifier,
        )
        .fetchPlanningData();
  }

  Future<List<TrackSearch>?> Function() _fetchWatchlistData(
    int syncId,
    ItemType itemType,
  ) {
    return () async => await ref
        .read(
          trackStateProvider(
            track: Track(syncId: syncId, status: TrackStatus.completed),
            itemType: itemType,
            widgetRef: ref,
          ).notifier,
        )
        .fetchWatchlistData();
  }

  void _openSwitchProviderDialog(
    AppLocalizations l10n, {
    bool showManga = true,
    bool showAnime = true,
  }) {
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Text(l10n.track_library_switch),
          content: SingleChildScrollView(
            child: Column(
              children: [
                _getListile(
                  l10n,
                  TrackerProviders.myAnimeList.syncId,
                  showManga: showManga,
                  showAnime: showAnime,
                ),
                _getListile(
                  l10n,
                  TrackerProviders.anilist.syncId,
                  showManga: showManga,
                  showAnime: showAnime,
                ),
                _getListile(
                  l10n,
                  TrackerProviders.kitsu.syncId,
                  showManga: showManga,
                  showAnime: showAnime,
                ),
                _getListile(
                  l10n,
                  TrackerProviders.local.syncId,
                  showManga: showManga,
                  showAnime: showAnime,
                ),
                _getListile(
                  l10n,
                  TrackerProviders.malsync.syncId,
                  showManga: showManga,
                  showAnime: showAnime,
                ),
                if (showAnime || !showManga) ...[
                  _getListile(
                    l10n,
                    TrackerProviders.simkl.syncId,
                    showManga: showManga,
                    showAnime: showAnime,
                  ),
                  _getListile(
                    l10n,
                    TrackerProviders.trakt.syncId,
                    showManga: showManga,
                    showAnime: showAnime,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  void _openSwitchTypeDialog(AppLocalizations l10n, int syncId) {
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Text(l10n.track_library_switch),
          content: SingleChildScrollView(
            child: Column(
              children: [
                _getListile(l10n, syncId, isManga: true),
                _getListile(l10n, syncId, isManga: false),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _getListile(
    AppLocalizations l10n,
    int syncId, {
    bool? isManga,
    bool showManga = true,
    bool showAnime = true,
  }) {
    final isLoggedIn = _preferences.any((p) => p.syncId == syncId);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        leading: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: trackInfos(syncId).$3,
          ),
          width: 60,
          height: 70,
          child: isManga == null
              ? trackerIcon(syncId)
              : Icon(
                  isManga ? Icons.collections_bookmark : Icons.video_collection,
                  size: 30,
                ),
        ),
        title: Text(
          isManga == null
              ? trackInfos(syncId).$2
              : isManga
              ? l10n.manga
              : l10n.anime,
        ),
        enabled: isLoggedIn,
        onTap: () {
          final isAnimeOnlyTracker =
              syncId == TrackerProviders.simkl.syncId ||
              syncId == TrackerProviders.trakt.syncId;
          if (isManga == null &&
              !isAnimeOnlyTracker &&
              showManga &&
              showAnime) {
            context.pop();
            _openSwitchTypeDialog(l10n, syncId);
          } else {
            // With one media type hidden, there is nothing to pick from.
            final targetIsManga =
                isManga ?? (!isAnimeOnlyTracker && (showManga || !showAnime));
            ref.read(lastTrackerLibraryLocationStateProvider.notifier).set((
              syncId,
              targetIsManga,
            ));
            context.pop();
          }
        },
      ),
    );
  }
}
