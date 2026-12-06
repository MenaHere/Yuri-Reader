import 'package:yuri_reader/main.dart';
import 'package:yuri_reader/models/manga.dart';
import 'package:yuri_reader/models/settings.dart';
import 'package:yuri_reader/models/track.dart';
import 'package:yuri_reader/models/track_search.dart';
import 'package:yuri_reader/modules/more/settings/track/providers/track_providers.dart';
import 'package:yuri_reader/services/trackers/anilist.dart';
import 'package:yuri_reader/services/trackers/base_tracker.dart';
import 'package:yuri_reader/services/trackers/kitsu.dart';
import 'package:yuri_reader/services/trackers/local_tracker.dart';
import 'package:yuri_reader/services/trackers/malsync.dart';
import 'package:yuri_reader/services/trackers/myanimelist.dart';
import 'package:yuri_reader/services/trackers/simkl.dart';
import 'package:yuri_reader/services/trackers/trakt_tv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
part 'track_state_providers.g.dart';

/// Sends what was read or watched to the trackers, on a Ref that lives as
/// long as the app. A tracker answers over the network, by when the reader or
/// player that asked may have closed: its Ref, which the answer used to be
/// written through, was gone by then, and the crash came with it (#1079).
final trackerSyncProvider = Provider<TrackerSync>(
  (ref) => TrackerSync(ref),
  name: 'TrackerSync',
);

class TrackerSync {
  TrackerSync(this.ref);

  final Ref ref;

  Future<void> update(Track track, ItemType itemType) => ref
      .read(
        trackStateProvider(
          track: track,
          itemType: itemType,
          widgetRef: ref,
        ).notifier,
      )
      .updateManga();
}

@riverpod
class TrackState extends _$TrackState {
  @override
  Track build({
    Track? track,
    required ItemType? itemType,
    required dynamic widgetRef,
  }) {
    return track!;
  }

  BaseTracker getNotifier(int syncId) {
    return switch (syncId) {
      1 => widgetRef.read(
        myAnimeListProvider(
          syncId: syncId,
          itemType: itemType,
          widgetRef: widgetRef,
        ).notifier,
      ),
      2 => widgetRef.read(
        anilistProvider(
          syncId: syncId,
          itemType: itemType,
          widgetRef: widgetRef,
        ).notifier,
      ),
      3 => widgetRef.read(
        kitsuProvider(
          syncId: syncId,
          itemType: itemType,
          widgetRef: widgetRef,
        ).notifier,
      ),
      4 => widgetRef.read(
        simklProvider(
          syncId: syncId,
          itemType: itemType,
          widgetRef: widgetRef,
        ).notifier,
      ),
      5 => widgetRef.read(
        traktTvProvider(
          syncId: syncId,
          itemType: itemType,
          widgetRef: widgetRef,
        ).notifier,
      ),
      6 => MalSyncTracker(),
      // The on-device tracker (#52). It takes a fresh id rather than the
      // bridge's, and this switch is where that id has to be understood.
      7 => widgetRef.read(
        localTrackerProvider(
          syncId: syncId,
          itemType: itemType,
          widgetRef: widgetRef,
        ).notifier,
      ),
      _ => throw Exception('Unsupported syncId: $syncId'),
    };
  }

  void writeBack(Track t) {
    widgetRef
        .read(tracksProvider(syncId: t.syncId!).notifier)
        .updateTrackManga(t, itemType!);
  }

  Future updateManga() async {
    final syncId = track!.syncId!;
    Track updateTrack = await getNotifier(syncId).update(track!, _isManga);
    writeBack(updateTrack);
  }

  int getScoreMaxValue() {
    final syncId = track!.syncId!;
    if (syncId == 2) {
      final tracker = getNotifier(syncId);
      return tracker.getScoreValue().$1;
    } else {
      return 10;
    }
  }

  String getTextMapper(String numberText) {
    final syncId = track!.syncId!;
    if (syncId == 2) {
      final tracker = getNotifier(syncId);
      return tracker.displayScore(int.parse(numberText));
    } else {
      return numberText;
    }
  }

  int getScoreStep() {
    final syncId = track!.syncId!;
    if (syncId == 2) {
      final tracker = getNotifier(syncId);
      return tracker.getScoreValue().$2;
    } else {
      return 1;
    }
  }

  String displayScore(int score) {
    final syncId = track!.syncId!;
    if (syncId == 2) {
      final tracker = getNotifier(syncId);
      return tracker.displayScore(score);
    } else {
      return score.toString();
    }
  }

  bool get _isManga => itemType == ItemType.manga;

  Future setTrackSearch(
    TrackSearch trackSearch,
    int mangaId,
    int syncId,
  ) async {
    Track? findManga;
    final newTrack = Track(
      mangaId: mangaId,
      score: 0,
      syncId: syncId,
      mediaId: trackSearch.mediaId,
      trackingUrl: trackSearch.trackingUrl,
      title: trackSearch.title,
      lastChapterRead: 0,
      totalChapter: trackSearch.totalChapter,
      status: _isManga ? TrackStatus.planToRead : TrackStatus.planToWatch,
      startedReadingDate: 0,
      finishedReadingDate: 0,
    );
    final tracker = getNotifier(syncId);

    if (syncId == TrackerProviders.myAnimeList.syncId) {
      findManga = await tracker.findLibItem(newTrack, _isManga);
    } else if (syncId == TrackerProviders.anilist.syncId) {
      findManga = await tracker.findLibItem(newTrack, _isManga);
      findManga ??= await tracker.update(newTrack, _isManga);
    } else if (syncId == TrackerProviders.kitsu.syncId) {
      findManga = await tracker.update(newTrack, _isManga);
    } else if (syncId == TrackerProviders.simkl.syncId) {
      findManga = await tracker.findLibItem(newTrack, _isManga);
    } else if (syncId == TrackerProviders.trakt.syncId) {
      findManga = await tracker.findLibItem(newTrack, _isManga);
    } else if (syncId == TrackerProviders.malsync.syncId) {
      findManga = await tracker.update(newTrack, _isManga);
    }
    writeBack(findManga!);
  }

  /// Starts tracking [manga] on the local tracker: there is nothing to
  /// search for, the entry is the series itself.
  Future<void> trackLocally(Manga manga) async {
    final track = newLocalTrack(manga, await manga.chapters.count());
    writeBack(await getNotifier(track.syncId!).update(track, _isManga));
  }

  List<TrackStatus> getStatusList() {
    List<TrackStatus> list = [];
    final syncId = track!.syncId!;
    final tracker = getNotifier(syncId);
    List<TrackStatus> statusList = tracker.statusList(_isManga);
    for (var element in TrackStatus.values) {
      if (statusList.contains(element)) {
        list.add(element);
      }
    }
    return list;
  }

  Future<Track?> findManga() async {
    final syncId = track!.syncId!;
    final tracker = getNotifier(syncId);
    return await tracker.findLibItem(track!, _isManga);
  }

  Future<List<TrackSearch>?> search(String query) async {
    final syncId = track!.syncId!;
    final tracker = getNotifier(syncId);
    return await tracker.search(query, _isManga);
  }

  Future<List<TrackSearch>?> fetchGeneralData({String? rankingType}) async {
    final syncId = track!.syncId!;
    final tracker = getNotifier(syncId);
    return rankingType != null
        ? await tracker.fetchGeneralData(
            isManga: _isManga,
            rankingType: rankingType,
          )
        : await tracker.fetchGeneralData(isManga: _isManga);
  }

  Future<List<TrackSearch>?> fetchUserData() async {
    final syncId = track!.syncId!;
    final tracker = getNotifier(syncId);
    return await tracker.fetchUserData(isManga: _isManga);
  }

  // AniList exclusive: Plan to read / Plan to watch
  Future<List<TrackSearch>?> fetchPlanningData() async {
    final syncId = track!.syncId!;
    if (syncId != TrackerProviders.anilist.syncId) return [];
    final tracker = widgetRef.read(
      anilistProvider(
        syncId: syncId,
        itemType: itemType,
        widgetRef: widgetRef,
      ).notifier,
    );
    return await tracker.fetchPlanningData(isManga: _isManga);
  }

  // Trakt exclusive: Watchlist
  Future<List<TrackSearch>?> fetchWatchlistData() async {
    final syncId = track!.syncId!;
    if (syncId != TrackerProviders.trakt.syncId) return [];
    final tracker = widgetRef.read(
      traktTvProvider(
        syncId: syncId,
        itemType: itemType,
        widgetRef: widgetRef,
      ).notifier,
    );
    return await tracker.fetchWatchlistData(isManga: _isManga);
  }

  Future<bool> checkRefresh() async {
    final syncId = track!.syncId!;
    final tracker = getNotifier(syncId);
    return await tracker.checkRefresh();
  }
}

@riverpod
class LastTrackerLibraryLocationState
    extends _$LastTrackerLibraryLocationState {
  @override
  (int, bool) build() {
    final value = isar.settings.getSync(227)!.lastTrackerLibraryLocation;
    if (value != null) {
      final data = value.split(",");
      return (int.parse(data[0]), bool.parse(data[1]));
    }
    return (TrackerProviders.myAnimeList.syncId, false);
  }

  void set((int, bool) value) {
    final settings = isar.settings.getSync(227);
    final val = "${value.$1},${value.$2}";
    state = value;
    isar.writeTxnSync(
      () => isar.settings.putSync(
        settings!
          ..lastTrackerLibraryLocation = val
          ..updatedAt = DateTime.now().millisecondsSinceEpoch,
      ),
    );
  }
}
