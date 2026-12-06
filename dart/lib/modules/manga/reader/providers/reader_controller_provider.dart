import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:yuri_reader/models/chapter.dart';
import 'package:yuri_reader/modules/more/settings/reader/providers/reader_state_provider.dart';
import 'package:yuri_reader/utils/chapter_recognition.dart';
import 'package:yuri_reader/modules/manga/reader/mixins/chapter_reader_settings_mixin.dart';
import 'package:yuri_reader/modules/manga/reader/mixins/chapter_controller_mixin.dart';
import 'package:yuri_reader/models/settings.dart';
import 'package:yuri_reader/modules/more/providers/incognito_mode_state_provider.dart';
import 'package:yuri_reader/repositories/chapter_repository.dart';
import 'package:yuri_reader/repositories/settings_repository.dart';
import 'package:yuri_reader/modules/more/settings/downloads/providers/downloads_state_provider.dart';
import 'package:yuri_reader/modules/malsync/malsync_flash.dart';
import 'package:yuri_reader/utils/extensions/chapter_extensions.dart';
import 'package:yuri_reader/services/download_manager/delete_after_reading.dart';
import 'package:yuri_reader/utils/extensions/manga_extensions.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
part 'reader_controller_provider.g.dart';

@riverpod
class CurrentIndex extends _$CurrentIndex {
  @override
  int build(Chapter chapter) {
    final incognitoMode = ref.watch(incognitoModeStateProvider);
    if (incognitoMode) return 0;
    return ref
        .read(readerControllerProvider(chapter: chapter).notifier)
        .getPageIndex();
  }

  void setCurrentIndex(int currentIndex) {
    state = currentIndex;
  }
}

BoxFit getBoxFit(ScaleType scaleType) {
  return switch (scaleType) {
    ScaleType.fitHeight => BoxFit.fitHeight,
    ScaleType.fitWidth => BoxFit.fitWidth,
    ScaleType.fitScreen => BoxFit.contain,
    ScaleType.originalSize => BoxFit.cover,
    ScaleType.smartFit => BoxFit.contain,
    _ => BoxFit.cover,
  };
}

@riverpod
class ReaderController extends _$ReaderController
    with ChapterControllerMixin, ChapterReaderSettingsMixin {
  @override
  KeepAliveLink build({required Chapter chapter}) {
    _keepAliveLink = ref.keepAlive();
    return _keepAliveLink!;
  }

  KeepAliveLink? _keepAliveLink;
  KeepAliveLink? get keepAliveLink => _keepAliveLink;

  // Keep incognitoMode as a final field so it is read from Isar only once.
  @override
  final bool incognitoMode = settingsRepository.current.incognitoMode!;

  // ---------------------------------------------------------------------------
  // Reader-specific settings
  // ---------------------------------------------------------------------------

  ReaderMode getReaderMode() {
    final personalReaderModeList =
        getIsarSetting().personalReaderModeList ?? [];
    final personalReaderMode = personalReaderModeList.where(
      (element) => element.mangaId == getManga().id,
    );
    if (personalReaderMode.isNotEmpty) {
      return personalReaderMode.first.readerMode;
    }
    return ref.read(defaultReadingModeStateProvider);
  }

  void setReaderMode(ReaderMode newReaderMode) {
    _cachedIsContinuousLike = null;
    List<PersonalReaderMode>? personalReaderModeLists = [];
    for (var personalReaderMode
        in getIsarSetting().personalReaderModeList ?? []) {
      if (personalReaderMode.mangaId != getManga().id) {
        personalReaderModeLists.add(personalReaderMode);
      }
    }
    personalReaderModeLists.add(
      PersonalReaderMode()
        ..mangaId = getManga().id
        ..readerMode = newReaderMode,
    );
    settingsRepository.save(
      getIsarSetting()..personalReaderModeList = personalReaderModeLists,
    );
    onSettingsMutated();
  }

  // ---------------------------------------------------------------------------
  // Page tracking
  // ---------------------------------------------------------------------------

  int? _cachedPageLength;
  int getCachedPageLength([List fallback = const []]) {
    return _cachedPageLength ??= getPageLength(fallback);
  }

  bool? _cachedIsContinuousLike;
  bool getCachedIsContinuousLike() {
    return _cachedIsContinuousLike ??= getReaderMode().isVerticalContinuous;
  }

  int getPageIndex() {
    if (incognitoMode) return 0;
    final chapterPageIndexList = getIsarSetting().chapterPageIndexList ?? [];
    final index = chapterPageIndexList.where(
      (element) => element.chapterId == chapter.id,
    );
    return chapter.isRead!
        ? 0
        : index.isNotEmpty
        ? index.first.index!
        : 0;
  }

  int getPageLength(List pages) {
    return pages.length;
  }

  int? _lastSavedIndex;
  // The tracker bump fires once per chapter, when the completion threshold is
  // first crossed - not on every page after it.
  bool _syncThresholdFired = false;
  void setPageIndex(
    int newIndex,
    bool save, [
    List pageUrlsFallback = const [],
  ]) {
    if (incognitoMode) return;
    final pageLength = getCachedPageLength(pageUrlsFallback);
    if (pageLength == 0 || (!save && newIndex == _lastSavedIndex)) return;
    _lastSavedIndex = newIndex;
    final isContinuousLike = getCachedIsContinuousLike();
    final isRead = isContinuousLike
        ? (newIndex + 2) >= pageLength - 1
        : (newIndex + 2) >= pageLength;
    // MAL-Sync bumps the tracker at the configured completion percentage
    // (mangaCompletionPercentage, default 90), not at the very end.
    final atSyncThreshold = !_syncThresholdFired &&
        newIndex >= (pageLength * malsyncCompletionPercentage.value / 100).floor();
    if (isRead || atSyncThreshold || save) {
      void executeSave() {
        if (incognitoMode) return;
        List<ChapterPageIndex>? chapterPageIndexs = [];
        for (var chapterPageIndex
            in getIsarSetting().chapterPageIndexList ?? []) {
          if (chapterPageIndex.chapterId != chapter.id &&
              (chapterPageIndex.index ?? 0) > 0) {
            chapterPageIndexs.add(chapterPageIndex);
          }
        }
        if (!isRead && newIndex > 0) {
          chapterPageIndexs.add(
            ChapterPageIndex()
              ..chapterId = chapter.id
              ..index = newIndex,
          );
        }
        if (!ref.mounted) return;
        // MAL-Sync tracks reading, not the app's read state: reaching the
        // sync threshold must bump the tracker even when the chapter is
        // already marked read (the reader skips read chapters otherwise).
        if (atSyncThreshold) {
          _syncThresholdFired = true;
          chapter.updateTrackChapterRead(ref);
        }
        if (chapter.isRead!) return;
        final autoReadDuplChap = ref.read(
          autoReadDuplicateChaptersStateProvider,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        final List<Chapter> siblings = [];
        if (isRead && autoReadDuplChap) {
          final manga = chapter.manga.value;
          if (manga != null) {
            final chapterNumber = ChapterRecognition().parseChapterNumber(
              manga.name!,
              chapter.name!,
            );
            for (final c in manga.chapters) {
              if (c.id == chapter.id || (c.isRead ?? false)) continue;
              final n = ChapterRecognition().parseChapterNumber(
                manga.name!,
                c.name!,
              );
              if (n == chapterNumber) {
                c.isRead = true;
                c.lastPageRead = '1';
                c.updatedAt = now;
                siblings.add(c);
              }
            }
          }
        }
        final chap = chapter;
        chapterRepository.writeTransaction(() {
          settingsRepository.putSync(
            getIsarSetting()
              ..chapterPageIndexList = chapterPageIndexs
              ..updatedAt = now,
          );
          chap.isRead = isRead;
          chap.lastPageRead = isRead ? '1' : (newIndex + 1).toString();
          chap.updatedAt = now;
          chapterRepository.putSync(chap);
          if (siblings.isNotEmpty) chapterRepository.putAllSync(siblings);
        });
        onSettingsMutated();
        if (isRead) {
          if (ref.read(deleteDownloadAfterReadingStateProvider)) {
            // Not now: the reader still shows this chapter, and may still
            // show the earlier ones it keeps loaded.
            final target = chapterToDeleteAfterReading(
              getManga().getChapterListForReading(),
              chapter,
              slot: ref.read(deleteAfterReadingSlotStateProvider),
              deleteBookmarked: ref.read(
                deleteBookmarkedAfterReadingStateProvider,
              ),
            );
            if (target != null) PendingDownloadDeletions.add(target);
          }
        }
      }

      if (save) {
        executeSave();
      } else {
        Future.microtask(executeSave);
      }
      return;
    }
  }
}