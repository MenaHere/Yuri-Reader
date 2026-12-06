import 'dart:async';
import 'dart:math';

import 'package:archive/archive_io.dart';
import 'package:bot_toast/bot_toast.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:material_ui/material_ui.dart';
import 'package:yuri_reader/eval/model/m_bridge.dart';
import 'package:yuri_reader/l10n/generated/app_localizations.dart';
import 'package:yuri_reader/eval/model/source_preference.dart';
import 'package:yuri_reader/models/category.dart';
import 'package:yuri_reader/services/background_work/background_work.dart';
import 'package:yuri_reader/models/chapter.dart';
import 'package:yuri_reader/models/custom_button.dart';
import 'package:yuri_reader/models/download.dart';
import 'package:yuri_reader/models/update.dart';
import 'package:yuri_reader/models/history.dart';
import 'package:yuri_reader/utils/error_toast.dart';
import 'package:yuri_reader/models/manga.dart';
import 'package:yuri_reader/models/settings.dart';
import 'package:yuri_reader/models/source.dart';
import 'package:yuri_reader/models/track.dart';
import 'package:yuri_reader/models/track_preference.dart';
import 'package:yuri_reader/modules/more/data_and_storage/providers/backup_decoder.dart';
import 'package:yuri_reader/modules/more/data_and_storage/providers/backup_format.dart';
import 'package:yuri_reader/modules/more/data_and_storage/providers/proto/BackupAniyomi.pb.dart';
import 'package:yuri_reader/modules/more/data_and_storage/providers/proto/BackupHistory.pb.dart';
import 'package:yuri_reader/modules/more/data_and_storage/providers/proto/BackupMihon.pb.dart';
import 'package:yuri_reader/modules/more/data_and_storage/providers/kotatsu_backup.dart';
import 'package:yuri_reader/modules/more/settings/appearance/providers/blend_level_state_provider.dart';
import 'package:yuri_reader/modules/more/settings/appearance/providers/flex_scheme_color_state_provider.dart';
import 'package:yuri_reader/modules/more/settings/appearance/providers/floating_navigation_bar_state_provider.dart';
import 'package:yuri_reader/modules/more/settings/appearance/providers/pure_black_dark_mode_state_provider.dart';
import 'package:yuri_reader/modules/more/settings/appearance/providers/theme_mode_state_provider.dart';
import 'package:yuri_reader/modules/more/settings/browse/providers/browse_state_provider.dart';
import 'package:yuri_reader/modules/more/settings/reader/providers/reader_state_provider.dart';
import 'package:yuri_reader/modules/more/settings/sync/providers/sync_providers.dart';
import 'package:yuri_reader/providers/l10n_providers.dart';
import 'package:yuri_reader/router/router.dart';
import 'package:yuri_reader/repositories/category_repository.dart';
import 'package:yuri_reader/repositories/chapter_repository.dart';
import 'package:yuri_reader/repositories/custom_button_repository.dart';
import 'package:yuri_reader/repositories/download_repository.dart';
import 'package:yuri_reader/repositories/history_repository.dart';
import 'package:yuri_reader/repositories/manga_repository.dart';
import 'package:yuri_reader/repositories/restore_repository.dart';
import 'package:yuri_reader/repositories/settings_repository.dart';
import 'package:yuri_reader/repositories/source_preference_repository.dart';
import 'package:yuri_reader/repositories/source_repository.dart';
import 'package:yuri_reader/repositories/track_repository.dart';
import 'package:yuri_reader/repositories/update_repository.dart';
import 'package:yuri_reader/services/sync_server.dart';
import 'package:yuri_reader/utils/constant.dart';
import 'package:protobuf/protobuf.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
part 'restore.g.dart';

/// Restores the backup at [path], replacing or merging into the library.
///
/// Throws when the restore fails, and leaves reporting it to the caller: the
/// restore flows announce the outcome themselves, so an error swallowed here
/// used to be followed by their success message.
@riverpod
Future<void> doRestore(
  Ref ref, {
  required String path,
  required BuildContext context,
  bool merge = false,
  Map<String, bool> categoryDecisions = const {},
  Map<String, int> sourceDecisions = const {},
  // Already-decoded/decrypted mangayomi-format backup, if the caller ran
  // decodeMangayomiBackup itself to preview it first. Skips re-decoding
  // (and re-prompting for a password) here.
  Map<String, dynamic>? decodedMangayomiBackup,
  // Caller's answer to "upload this restore to your sync server?", asked
  // only when a server was connected. true = upload, false = the user chose
  // to turn sync off instead (so stale server data can't come back and
  // undo this restore), null = no server was connected, nothing to do.
  bool? syncAfterRestore,
}) async {
  // Without this, doRestore is autoDispose with only the calling widget's
  // watch keeping it alive — if that widget unmounts mid-restore (dialog
  // closes, screen pops), the provider gets disposed mid-flight and every
  // ref use below throws UnmountedRefException.
  final keepAliveLink = ref.keepAlive();
  // Resolved before any await, so it's safe to use after one.
  final l10n = l10nLocalizations(context);
  // Yield once first: doRestore is itself a provider, and mutating another
  // provider synchronously before its first await counts as modifying it
  // "during initialization", which Riverpod forbids. A microtask (not a
  // real delay) so no frame runs in between — a real delay let the busy
  // dialog close and unmount this autoDispose provider's context first.
  await Future<void>.value();
  // Blocks the auto-sync timer and any manual sync trigger until this
  // restore (and its post-restore upload, if any) finishes — otherwise
  // either could race the restore and pull stale server data back down.
  ref.read(restoreSyncGuardProvider.notifier).start();
  BackgroundWork.begin(BackgroundWorkKind.restore);
  var uploadStarted = false;
  try {
    // Zip filenames aren't encrypted even when file content is, so this
    // initial pass (no password) is always enough to list files and
    // determine backup type. Password resolution only happens below, and
    // only for the mangayomi format, right before reading file *content*.
    final probeStream = InputFileStream(path);
    final Archive archive;
    try {
      archive = ZipDecoder().decodeStream(probeStream);
    } finally {
      probeStream.close();
    }
    final backupType = checkBackupType(path, archive);
    switch (backupType) {
      case BackupType.mangayomi:
        if (!context.mounted) return;
        final backup =
            decodedMangayomiBackup ??
            await decodeMangayomiBackup(path, context);
        final restoreProvider = restoreBackupProvider(
          backup,
          merge: merge,
          categoryDecisions: categoryDecisions,
          sourceDecisions: sourceDecisions,
        );
        // Listened to so the auto-dispose sub-provider lives until we're done.
        ref.listen(restoreProvider, (_, _) {}, onError: (_, _) {});
        await ref.read(restoreProvider.future);
        break;
      case BackupType.kotatsu:
        final restoreProvider = restoreKotatsuBackupProvider(archive);
        ref.listen(restoreProvider, (_, _) {}, onError: (_, _) {});
        await ref.read(restoreProvider.future);
        break;
      case BackupType.mihon:
      case BackupType.aniyomi:
      case BackupType.neko:
        final restoreProvider = restoreTachiBkBackupProvider(
          path,
          backupType,
          merge: merge,
          categoryDecisions: categoryDecisions,
          sourceDecisions: sourceDecisions,
        );
        ref.listen(restoreProvider, (_, _) {}, onError: (_, _) {});
        await ref.read(restoreProvider.future);
        break;
      default:
    }
    if (backupType != BackupType.unknown) {
      showBotToast("Backup restored!");
      if (syncAfterRestore == false) {
        // User declined to push this restore to the server — turn sync off
        // rather than leave it running, since the next sync would otherwise
        // pull the server's old data back down and undo the restore.
        final syncNotifier = ref.read(synchingProvider(syncId: 1).notifier);
        syncNotifier.setSyncOn(false);
        syncNotifier.setAutoSyncFrequency(0);
        if (l10n != null) botToast(l10n.sync_disabled_after_restore);
      } else if (syncAfterRestore == true && l10n != null) {
        // Sync may have been disabled by a previous restore — re-enable it
        // before pushing, since startSync below is the connection check
        // (its own error handling reports a bad server/credentials).
        ref.read(synchingProvider(syncId: 1).notifier).setSyncOn(true);
        // Not awaited: this pushes to the sync server over the network, and
        // shouldn't hold up the restore flow (e.g. a caller's busy dialog)
        // waiting on it. It owns clearing the guard once it settles.
        uploadStarted = true;
        unawaited(
          _uploadToSyncServerIfConnected(ref, l10n, keepAliveLink.close),
        );
      }
    } else {
      showBotToast("Backup Type not supported!");
    }
  } finally {
    BackgroundWork.end(BackgroundWorkKind.restore);
    if (!uploadStarted) {
      ref.read(restoreSyncGuardProvider.notifier).finish();
      // Released on a later event-loop turn so the provider isn't disposed
      // before its future has delivered the result to the caller.
      Timer.run(keepAliveLink.close);
    }
  }
}

/// Pushes the just-restored data to the sync server (if connected) so it
/// isn't left holding the pre-restore state, which the next sync would
/// otherwise pull back down and undo the restore. Silently skipped when no
/// server is configured. Always clears the restore guard on the way out,
/// since doRestore hands off ownership of it to this function once called.
Future<void> _uploadToSyncServerIfConnected(
  Ref ref,
  AppLocalizations l10n,
  void Function() releaseKeepAlive,
) async {
  try {
    final syncPreference = ref.read(synchingProvider(syncId: 1));
    final connected =
        (syncPreference.authToken?.isNotEmpty ?? false) &&
        (syncPreference.server?.isNotEmpty ?? false);
    if (!connected) return;
    botToast(l10n.restore_sync_uploading);
    // silent: true suppresses startSync's own generic "Starting/Finished"
    // toasts (this one is restore-specific below) - it still shows its own
    // "Sync failed" toast on failure, so that case doesn't need one here.
    final success = await ref
        .read(syncServerProvider(syncId: 1).notifier)
        .startSync(l10n, true, upload: true, bypassRestoreGuard: true);
    if (success) {
      botToast(l10n.restore_sync_upload_success);
    }
  } catch (e, s) {
    recordError(e, stack: s, source: 'restore_sync_upload');
    botToast(
      "Backup restored, but couldn't push it to your sync server: $e. "
      "The server still has the old data until the next successful sync.",
    );
  } finally {
    ref.read(restoreSyncGuardProvider.notifier).finish();
    releaseKeepAlive();
  }
}

void showBotToast(String text) {
  BotToast.showNotification(
    animationDuration: const Duration(milliseconds: 200),
    animationReverseDuration: const Duration(milliseconds: 200),
    duration: const Duration(seconds: 5),
    backButtonBehavior: BackButtonBehavior.none,
    leading: (_) => Image.asset(appIconAssets[1], height: 40),
    title: (_) => Text(text, style: TextStyle(fontWeight: FontWeight.bold)),
    enableSlideOff: true,
    onlyOne: true,
    crossPage: true,
  );
}

@riverpod
Future<void> restoreBackup(
  Ref ref,
  Map<String, dynamic> backup, {
  bool full = true,
  // When true, adds this backup's library into the existing one instead of
  // wiping it first - only categories/manga/chapters/history/updates
  // participate (mirrors what Mihon-family merge covers; device config like
  // settings/sources/customButtons is a replace-only concept either way).
  bool merge = false,
  Map<String, bool> categoryDecisions = const {},
  Map<String, int> sourceDecisions = const {},
}) async {
  final version = backup['version'];
  if (["1", "2"].any((e) => e == version)) {
    try {
      final manga = (backup["manga"] as List?)
          ?.map((e) => Manga.fromJson(e)..itemType = convertToItemType(e))
          .toList();
      final chapters = (backup["chapters"] as List?)
          ?.map((e) => Chapter.fromJson(e))
          .toList();
      final categories = (backup["categories"] as List?)
          ?.map(
            (e) =>
                Category.fromJson(e)
                  ..forItemType = convertToItemTypeCategory(e),
          )
          .toList();
      final track = (backup["tracks"] as List?)
          ?.map((e) => Track.fromJson(e)..itemType = convertToItemType(e))
          .toList();
      final trackPreferences = (backup["trackPreferences"] as List?)
          ?.map((e) => TrackPreference.fromJson(e))
          .toList();
      final history = (backup["history"] as List?)
          ?.map((e) => History.fromJson(e)..itemType = convertToItemType(e))
          .toList();
      final downloads = (backup["downloads"] as List?)
          ?.map((e) => Download.fromJson(e))
          .toList();
      final settings = (backup["settings"] as List?)
          ?.map((e) => Settings.fromJson(e))
          .toList();
      final extensions = (backup["extensions"] as List?)
          ?.map((e) => Source.fromJson(e)..itemType = convertToItemType(e))
          .toList();
      final sourcesPrefs = (backup["extensions_preferences"] as List?)
          ?.map((e) => SourcePreference.fromJson(e))
          .toList();
      final updates = (backup["updates"] as List?)
          ?.map((e) => Update.fromJson(e))
          .toList();
      final customButtons = (backup["customButtons"] as List?)
          ?.map((e) => CustomButton.fromJson(e))
          .toList();

      final currentSettings = settingsRepository.currentOrNull;
      await restoreRepository.run(() {
        // Device config first: the merge below binds each manga to an
        // installed source by name, so the sources must already be in place
        // or the manga is left without a live source. Restoring it here also
        // means a merge brings the backup's sources/settings across, not just
        // a replace.
        if (full) {
          if (trackPreferences != null) {
            trackRepository.clearPreferencesSync();
            trackRepository.putAllPreferencesSync(trackPreferences);
          }
          sourceRepository.clearSync();
          if (extensions != null) {
            sourceRepository.putAllSync(extensions);
          }
          sourcePreferenceRepository.clearSync();
          if (sourcesPrefs != null) {
            sourcePreferenceRepository.putAllSync(sourcesPrefs);
          }
          settingsRepository.clearSync();
          if (settings != null) {
            settingsRepository.putAllSync(
              settings
                  .map(
                    (settings) => currentSettings == null
                        ? settings
                        : _preserveDeviceLocalSettings(
                            settings,
                            currentSettings,
                          ),
                  )
                  .toList(),
            );
          }
          customButtonRepository.clearSync();
          if (customButtons != null) {
            customButtonRepository.putAllSync(customButtons);
          }
        }

        if (merge) {
          _mergeMangayomiBackup(
            manga: manga,
            chapters: chapters,
            categories: categories,
            history: history,
            updates: updates,
            categoryDecisions: categoryDecisions,
            sourceDecisions: sourceDecisions,
          );
          return;
        }
        mangaRepository.clearSync();
        if (manga != null) {
          mangaRepository.putAllSync(manga);
          if (chapters != null) {
            chapterRepository.clearSync();
            final mangaMap = {for (var m in mangaRepository.getAll()) m.id!: m};
            final chaptersToPut = <Chapter>[];
            for (var chapter in chapters) {
              final manga = mangaMap[chapter.mangaId];
              if (manga != null) {
                chapter.manga.value = manga;
                chaptersToPut.add(chapter);
              }
            }
            chapterRepository.putAllSync(chaptersToPut);
            for (var chapter in chaptersToPut) {
              chapter.manga.saveSync();
            }

            final chapterMap = {
              for (var c in chapterRepository.getAll()) c.id!: c,
            };

            if (full) {
              downloadRepository.clearSync();
              if (downloads != null) {
                final downloadsToPut = <Download>[];
                for (var download in downloads) {
                  final chapter = chapterMap[download.id];
                  if (chapter != null) {
                    download.chapter.value = chapter;
                    downloadsToPut.add(download);
                  }
                }
                downloadRepository.putAllSync(downloadsToPut);
                for (var download in downloadsToPut) {
                  download.chapter.saveSync();
                }
              }
            }

            historyRepository.clearSync();
            if (history != null) {
              final historyToPut = <History>[];
              for (var element in history) {
                final chapter = chapterMap[element.chapterId];
                if (chapter != null) {
                  element.chapter.value = chapter;
                  historyToPut.add(element);
                }
              }
              historyRepository.putAllSync(historyToPut);
              for (var element in historyToPut) {
                element.chapter.saveSync();
              }
            }

            updateRepository.clearSync();
            if (updates != null) {
              final chapterMapByKey = {
                for (var c in chapterMap.values) "${c.mangaId}_${c.name}": c,
              };
              final updatesToPut = <Update>[];
              for (var update in updates) {
                final matchingChapter =
                    chapterMapByKey["${update.mangaId}_${update.chapterName}"];
                if (matchingChapter != null) {
                  update.chapter.value = matchingChapter;
                  updatesToPut.add(update);
                }
              }
              updateRepository.putAllSync(updatesToPut);
              for (var update in updatesToPut) {
                update.chapter.saveSync();
              }
            }
          }

          categoryRepository.clearSync();
          if (categories != null) {
            categoryRepository.putAllSync(categories);
          }
        }

        trackRepository.clearSync();
        if (track != null) {
          trackRepository.putAllSync(track);
        }

      });
      if (full) {
        _invalidateCommonState(ref);
      }
      // Debug-only: the state a restore actually wrote, so an import that
      // looks wrong in the UI can be checked against the database.
      if (kDebugMode) {
        final restored = settingsRepository.currentOrNull;
        debugPrint(
          '[MangayomiImport] restored: '
          'repos='
          '${restored?.mangaExtensionsRepo?.map((r) => r.jsonUrl).toList()} '
          'jre=${restored?.jrePath} extServer=${restored?.extensionServerPath} '
          'proxy=${restored?.androidProxyServer} '
          'sources=${sourceRepository.getAll().length} '
          'manga=${mangaRepository.getAll().length}',
        );
      }
    } catch (e) {
      rethrow;
    }
  } else {
    throw "Failed to restore the backup";
  }
}

/// Adds a mangayomi-format backup's library into the existing one instead of
/// wiping it first. Mirrors what restoreTachiBkBackup already does for
/// Mihon-family merges: match manga by link, keep the existing entry's
/// state on conflict, only carry over chapters/history/updates that don't
/// already exist. Everything here re-inserts with a fresh id rather than
/// reusing the backup's original one - unlike a full replace (which clears
/// the tables first, so reusing ids is safe), a merge runs against a
/// non-empty library where the backup's ids could belong to something else
/// entirely on this device.
void _mergeMangayomiBackup({
  required List<Manga>? manga,
  required List<Chapter>? chapters,
  required List<Category>? categories,
  required List<History>? history,
  required List<Update>? updates,
  required Map<String, bool> categoryDecisions,
  required Map<String, int> sourceDecisions,
}) {
  final oldToNewCategoryId = <int, int>{};
  if (categories != null) {
    final existingCategories = categoryRepository.getAll();
    for (final category in categories) {
      final oldId = category.id;
      final existing = existingCategories.firstWhereOrNull(
        (c) => c.name == category.name && c.forItemType == category.forItemType,
      );
      if (existing != null) {
        if (oldId != null) oldToNewCategoryId[oldId] = existing.id!;
        continue;
      }
      if (categoryDecisions[category.name] == false) continue;
      category.id = null;
      categoryRepository.putSync(category);
      if (oldId != null) oldToNewCategoryId[oldId] = category.id!;
    }
  }

  final oldToNewMangaId = <int, int>{};
  if (manga != null) {
    final existingMangaByKey = {
      for (final m in mangaRepository.getAll())
        if (m.link != null) '${m.itemType.index}|${m.link}': m,
    };
    for (final tempManga in manga) {
      final oldId = tempManga.id;
      final key = '${tempManga.itemType.index}|${tempManga.link}';
      final existing = tempManga.link != null ? existingMangaByKey[key] : null;
      final remappedCategories = (tempManga.categories ?? [])
          .map((id) => oldToNewCategoryId[id])
          .whereType<int>()
          .toList();
      if (existing != null) {
        existing.favorite = true;
        existing.categories = {
          ...?existing.categories,
          ...remappedCategories,
        }.toList();
        mangaRepository.putSync(existing);
        if (oldId != null) oldToNewMangaId[oldId] = existing.id!;
        continue;
      }
      final originalSourceName = tempManga.source ?? "Unknown";
      final decidedSourceId = sourceDecisions[originalSourceName];
      final boundSource = decidedSourceId != null
          ? sourceRepository.getById(decidedSourceId)
          : installedSourcesFor(tempManga.itemType).firstWhereOrNull(
              (s) => s.name?.toLowerCase() == originalSourceName.toLowerCase(),
            );
      tempManga.id = null;
      tempManga.categories = remappedCategories;
      tempManga.favorite = true;
      if (boundSource != null) {
        tempManga.sourceId = boundSource.id;
        tempManga.source = boundSource.name;
      } else {
        tempManga.sourceId = null;
      }
      mangaRepository.putSync(tempManga);
      if (oldId != null) oldToNewMangaId[oldId] = tempManga.id!;
    }
  }

  final oldToNewChapterId = <int, int>{};
  if (chapters != null) {
    final chapterIndexByMangaId = <int, _MangaChapterIndex>{};
    for (final tempChapter in chapters) {
      final newMangaId = tempChapter.mangaId != null
          ? oldToNewMangaId[tempChapter.mangaId]
          : null;
      if (newMangaId == null) continue;
      final index = chapterIndexByMangaId.putIfAbsent(
        newMangaId,
        () => _MangaChapterIndex.fromChapters(
          chapterRepository.getAllByMangaId(newMangaId),
        ),
      );
      final existingChapter = index.findMatch(tempChapter);
      if (existingChapter != null) {
        if (_reconcileChapterReadingState(existingChapter, tempChapter)) {
          chapterRepository.putSync(existingChapter);
        }
        if (tempChapter.id != null && existingChapter.id != null) {
          oldToNewChapterId[tempChapter.id!] = existingChapter.id!;
        }
        continue;
      }
      final mangaRef = mangaRepository.findById(newMangaId);
      if (mangaRef == null) continue;
      final oldId = tempChapter.id;
      tempChapter.id = null;
      tempChapter.mangaId = newMangaId;
      chapterRepository.putSync(tempChapter..manga.value = mangaRef);
      tempChapter.manga.saveSync();
      index.add(tempChapter);
      if (oldId != null) oldToNewChapterId[oldId] = tempChapter.id!;
    }
  }

  if (history != null) {
    final historyByMangaId = <int, List<History>>{};
    for (final tempHistory in history) {
      final newChapterId = tempHistory.chapterId != null
          ? oldToNewChapterId[tempHistory.chapterId]
          : null;
      final newMangaId = tempHistory.mangaId != null
          ? oldToNewMangaId[tempHistory.mangaId]
          : null;
      if (newChapterId == null || newMangaId == null) continue;
      final chapterRef = chapterRepository.findByIdSync(newChapterId);
      if (chapterRef == null) continue;

      final existingList = historyByMangaId.putIfAbsent(
        newMangaId,
        () => historyRepository.getAllByMangaId(newMangaId).toList(),
      );
      final existing = _pickHistoryToMerge(existingList, newChapterId);
      if (existing != null) {
        final existingTime = existing.readingTimeSeconds ?? 0;
        final incomingTime = tempHistory.readingTimeSeconds ?? 0;
        final mergedTime = incomingTime > existingTime
            ? incomingTime
            : existingTime;
        final incomingIsNewer = _isIncomingNewer(
          existingUpdatedAt: existing.updatedAt,
          existingDate: existing.date,
          incomingUpdatedAt: tempHistory.updatedAt,
          incomingDate: tempHistory.date,
        );
        if (incomingIsNewer) {
          existing
            ..mangaId = newMangaId
            ..chapterId = newChapterId
            ..chapter.value = chapterRef
            ..date = tempHistory.date ?? existing.date
            ..updatedAt = tempHistory.updatedAt ?? existing.updatedAt
            ..readingTimeSeconds = mergedTime;
          historyRepository.putSync(existing);
          existing.chapter.saveSync();
        } else if (mergedTime > existingTime) {
          existing.readingTimeSeconds = mergedTime;
          historyRepository.putSync(existing);
        }
        continue;
      }

      tempHistory.id = null;
      tempHistory.mangaId = newMangaId;
      tempHistory.chapterId = newChapterId;
      historyRepository.putSync(tempHistory..chapter.value = chapterRef);
      tempHistory.chapter.saveSync();
      existingList.add(tempHistory);
    }
  }

  if (updates != null) {
    final updatesByMangaAndName = <int, Map<String, Update>>{};
    for (final tempUpdate in updates) {
      final newMangaId = tempUpdate.mangaId != null
          ? oldToNewMangaId[tempUpdate.mangaId]
          : null;
      final chapterName = tempUpdate.chapterName;
      if (newMangaId == null || chapterName == null) continue;
      final chapter = chapterRepository.findByMangaIdAndName(
        newMangaId,
        chapterName,
      );
      if (chapter == null) continue;

      final existingByName = updatesByMangaAndName.putIfAbsent(
        newMangaId,
        () => {
          for (final u in updateRepository.getAllByMangaId(newMangaId))
            if (u.chapterName != null) u.chapterName!: u,
        },
      );
      final existing = existingByName[chapterName];
      if (existing != null) {
        if (_isIncomingNewer(
          existingUpdatedAt: existing.updatedAt,
          existingDate: existing.date,
          incomingUpdatedAt: tempUpdate.updatedAt,
          incomingDate: tempUpdate.date,
        )) {
          existing
            ..date = tempUpdate.date ?? existing.date
            ..updatedAt = tempUpdate.updatedAt ?? existing.updatedAt
            ..chapter.value = chapter;
          updateRepository.putSync(existing);
          existing.chapter.saveSync();
        }
        continue;
      }

      tempUpdate.id = null;
      tempUpdate.mangaId = newMangaId;
      updateRepository.putSync(tempUpdate..chapter.value = chapter);
      tempUpdate.chapter.saveSync();
      existingByName[chapterName] = tempUpdate;
    }
  }
}

/// Keeps the reading state of a chapter both sides have. A merge restore must
/// not drop progress made here, so the newer side wins and equal timestamps
/// merge additively.
bool _reconcileChapterReadingState(Chapter existing, Chapter incoming) {
  final existingUpdatedAt = existing.updatedAt ?? 0;
  final incomingUpdatedAt = incoming.updatedAt ?? 0;
  if (existingUpdatedAt > incomingUpdatedAt) return false;

  var changed = false;
  if (incomingUpdatedAt > existingUpdatedAt) {
    if (incoming.isRead != null && existing.isRead != incoming.isRead) {
      existing.isRead = incoming.isRead;
      changed = true;
    }
    if (incoming.isBookmarked != null &&
        existing.isBookmarked != incoming.isBookmarked) {
      existing.isBookmarked = incoming.isBookmarked;
      changed = true;
    }
    if ((incoming.lastPageRead ?? '').isNotEmpty &&
        existing.lastPageRead != incoming.lastPageRead) {
      existing.lastPageRead = incoming.lastPageRead;
      changed = true;
    }
    if (existing.updatedAt != incoming.updatedAt) {
      existing.updatedAt = incoming.updatedAt;
      changed = true;
    }
    return changed;
  }

  // Equal timestamps (including both 0): merge reading progress additively.
  if (incoming.isRead == true && existing.isRead != true) {
    existing.isRead = true;
    changed = true;
  }
  if (incoming.isBookmarked == true && existing.isBookmarked != true) {
    existing.isBookmarked = true;
    changed = true;
  }
  if ((existing.lastPageRead ?? '').isEmpty &&
      (incoming.lastPageRead ?? '').isNotEmpty) {
    existing.lastPageRead = incoming.lastPageRead;
    changed = true;
  }
  return changed;
}

History? _pickHistoryToMerge(List<History> entries, int chapterId) {
  if (entries.isEmpty) return null;
  final byChapter = entries.firstWhereOrNull((h) => h.chapterId == chapterId);
  if (byChapter != null) return byChapter;
  return entries.reduce(
    (best, current) =>
        _isIncomingNewer(
          existingUpdatedAt: best.updatedAt,
          existingDate: best.date,
          incomingUpdatedAt: current.updatedAt,
          incomingDate: current.date,
        )
        ? current
        : best,
  );
}

bool _isIncomingNewer({
  required int? existingUpdatedAt,
  required String? existingDate,
  required int? incomingUpdatedAt,
  required String? incomingDate,
}) {
  final existingTs = existingUpdatedAt ?? 0;
  final incomingTs = incomingUpdatedAt ?? 0;
  if (existingTs > 0 && incomingTs > 0 && existingTs != incomingTs) {
    return incomingTs > existingTs;
  }
  final existingEffective = existingTs > 0
      ? existingTs
      : (int.tryParse(existingDate ?? '') ?? 0);
  final incomingEffective = incomingTs > 0
      ? incomingTs
      : (int.tryParse(incomingDate ?? '') ?? 0);
  if (incomingEffective != existingEffective) {
    return incomingEffective > existingEffective;
  }
  return (int.tryParse(incomingDate ?? '') ?? 0) >
      (int.tryParse(existingDate ?? '') ?? 0);
}

/// Per-manga chapter index used during merge restore to resolve existing
/// chapters by non-empty URL first, then by name/scanlator or archive path.
class _MangaChapterIndex {
  _MangaChapterIndex();

  final Map<String, Chapter> _byUrl = {};
  final Map<(String, String), Chapter> _byNameAndScanlator = {};
  final Map<String, Chapter> _byName = {};
  final Map<String, Chapter> _byArchivePath = {};

  factory _MangaChapterIndex.fromChapters(List<Chapter> chapters) {
    final index = _MangaChapterIndex();
    for (final chapter in chapters) {
      index.add(chapter);
    }
    return index;
  }

  void add(Chapter chapter) {
    final url = chapter.url;
    if (url != null && url.isNotEmpty) {
      _byUrl.putIfAbsent(url, () => chapter);
    }
    final name = chapter.name;
    if (name != null && name.isNotEmpty) {
      final scanlator = (chapter.scanlator ?? '').trim();
      _byNameAndScanlator.putIfAbsent((name, scanlator), () => chapter);
      _byName.putIfAbsent(name, () => chapter);
    }
    final archivePath = chapter.archivePath;
    if (archivePath != null && archivePath.isNotEmpty) {
      _byArchivePath.putIfAbsent(archivePath, () => chapter);
    }
  }

  Chapter? findMatch(Chapter incoming) {
    final url = incoming.url;
    if (url != null && url.isNotEmpty) {
      return _byUrl[url];
    }
    final name = incoming.name;
    if (name != null && name.isNotEmpty) {
      final scanlator = (incoming.scanlator ?? '').trim();
      final exact = _byNameAndScanlator[(name, scanlator)];
      if (exact != null) return exact;
      if (scanlator.isEmpty) {
        return _byName[name];
      }
      final unscoped = _byNameAndScanlator[(name, '')];
      if (unscoped != null) return unscoped;
    }
    final archivePath = incoming.archivePath;
    if (archivePath != null && archivePath.isNotEmpty) {
      return _byArchivePath[archivePath];
    }
    return null;
  }
}

@riverpod
Future<void> restoreKotatsuBackup(Ref ref, Archive archive) async {
  try {
    final backup = parseKotatsuBackup(archive);
    await restoreRepository.run(() {
      categoryRepository.clearSync();
      mangaRepository.clearSync();
      chapterRepository.clearSync();
      downloadRepository.clearSync();
      historyRepository.clearSync();
      updateRepository.clearSync();
      // Tracker preferences are kept: a Kotatsu backup carries no tracker
      // data, so clearing them only loses this device's login setup.
      trackRepository.clearSync();

      final categoryIdMap = <int, int>{};
      for (final category in backup.categories) {
        final restoredId = categoryRepository.putSync(
          Category(
            name: category.name,
            forItemType: ItemType.manga,
            pos: category.position,
            hide: category.hidden,
          ),
        );
        final sourceId = category.sourceId;
        if (sourceId != null) categoryIdMap[sourceId] = restoredId;
      }

      for (final favourite in backup.mangas) {
        final tempManga = favourite.manga;
        final manga = Manga(
          source: tempManga["source"],
          author: tempManga["author"],
          artist: null,
          genre:
              (tempManga["tags"] as List?)
                  ?.map((t) => t["title"] as String)
                  .toList() ??
              [],
          imageUrl: tempManga["large_cover_url"],
          lang: 'en',
          link: tempManga["url"],
          name: tempManga["title"],
          status: Status.values.firstWhere(
            (s) =>
                s.name.toLowerCase() ==
                (tempManga["state"] as String?)?.toLowerCase(),
            orElse: () => Status.unknown,
          ),
          description: null,
          categories: remapKotatsuCategoryIds(favourite, categoryIdMap),
          itemType: ItemType.manga,
          favorite: true,
          sourceId: null,
        );
        mangaRepository.putSync(manga);
      }
    });
    _invalidateCommonState(ref);
  } catch (e) {
    rethrow;
  }
}

@riverpod
Future<void> restoreTachiBkBackup(
  Ref ref,
  String path,
  BackupType bkType, {
  bool merge = false,
  Map<String, bool> categoryDecisions = const {},
  Map<String, int> sourceDecisions = const {},
}) async {
  final inputStream = InputFileStream(path);
  final content = GZipDecoder().decodeBytes(inputStream.toUint8List());
  inputStream.close();
  final backup = BackupMihon.create();
  backup.mergeFromCodedBufferReader(
    CodedBufferReader(content, sizeLimit: 250 << 20),
  );
  // sourceCode is never null for a browsed-but-not-installed source (every
  // repo listing path defaults it to '' rather than leaving it null) - isAdded
  // is the only field that actually means "installed".
  final installedSources = sourceRepository
      .getAll()
      .where((s) => s.isAdded ?? false)
      .toList();
  Source? resolveSource(String originalName, ItemType itemType) {
    final decision = sourceDecisions[originalName];
    if (decision != null) return sourceRepository.getById(decision);
    return installedSources.firstWhereOrNull(
      (s) =>
          s.itemType == itemType &&
          s.name?.toLowerCase() == originalName.toLowerCase(),
    );
  }

  final categoryByOrder = <int, Category>{};
  await restoreRepository.run(() {
    if (!merge) {
      categoryRepository.clearSync();
      mangaRepository.clearSync();
      chapterRepository.clearSync();
      historyRepository.clearSync();
    }
    final existingCategories = merge
        ? categoryRepository.getByItemType(ItemType.manga)
        : <Category>[];
    for (var category in backup.backupCategories) {
      final order = protoInt(category.order);
      final existing = existingCategories.firstWhereOrNull(
        (c) => c.name == category.name,
      );
      if (existing != null) {
        if (categoryDecisions[category.name] == false) continue;
        categoryByOrder[order] = existing;
        continue;
      }
      final cat = Category(
        name: category.name,
        forItemType: ItemType.manga,
        pos: order,
      );
      categoryRepository.putSync(cat);
      categoryByOrder[order] = cat;
    }
    final existingMangaByLink = merge
        ? {
            for (var m in mangaRepository.getByItemType(ItemType.manga))
              if (m.link != null) m.link!: m,
          }
        : <String, Manga>{};
    for (var tempManga in backup.backupManga) {
      final sourceId = protoInt(tempManga.source);
      final categoryOrders = tempManga.categories.map(protoInt).toSet();
      final newCategoryIds = categoryOrders
          .map((o) => categoryByOrder[o]?.id)
          .whereType<int>()
          .toList();
      final existingManga = existingMangaByLink[tempManga.url];
      final Manga manga;
      final bool isNewManga = existingManga == null;
      if (existingManga != null) {
        manga = existingManga;
        manga.favorite = true;
        manga.categories = {...?manga.categories, ...newCategoryIds}.toList();
      } else {
        final originalSourceName =
            backup.backupSources
                .firstWhereOrNull((src) => protoInt(src.sourceId) == sourceId)
                ?.name ??
            "Unknown";
        final boundSource = resolveSource(originalSourceName, ItemType.manga);
        manga = Manga(
          source: boundSource?.name ?? originalSourceName,
          author: tempManga.author,
          artist: tempManga.artist,
          genre: tempManga.genre,
          imageUrl: tempManga.thumbnailUrl,
          lang: boundSource?.lang ?? 'en',
          link: tempManga.url,
          name: tempManga.title,
          status: convertStatusFromTachiBk(tempManga.status),
          description: tempManga.description,
          categories: newCategoryIds,
          itemType: ItemType.manga,
          favorite: true,
          dateAdded: protoInt(tempManga.dateAdded),
          lastUpdate: protoInt(tempManga.lastModifiedAt),
          sourceId: boundSource?.id,
        );
        if (bkType == BackupType.neko && boundSource == null) {
          manga.source = "MangaDex";
        }
      }
      mangaRepository.putSync(manga);
      final existingChaptersByUrl = merge && !isNewManga
          ? {
              for (var c in chapterRepository.getAllByMangaId(manga.id))
                if (c.url != null) c.url!: c,
            }
          : <String, Chapter>{};
      final chaptersByUrl = {...existingChaptersByUrl};
      History? history;
      for (var tempChapter in tempManga.chapters) {
        if (existingChaptersByUrl.containsKey(tempChapter.url)) continue;
        final chapter = Chapter(
          mangaId: manga.id!,
          name: tempChapter.name,
          dateUpload: bkType != BackupType.neko
              ? "${protoInt(tempChapter.dateUpload)}"
              : "${DateTime.now().millisecondsSinceEpoch - protoInt(tempChapter.dateUpload).abs()}",
          isBookmarked: tempChapter.bookmark,
          isRead: tempChapter.read,
          lastPageRead: protoInt(tempChapter.lastPageRead) != 0
              ? "${protoInt(tempChapter.lastPageRead)}"
              : "1",
          scanlator: tempChapter.scanlator,
          url: tempChapter.url,
        );
        chapterRepository.putSync(chapter..manga.value = manga);
        chapter.manga.saveSync();
        if (chapter.url != null) chaptersByUrl[chapter.url!] = chapter;
        if ((history == null ||
            int.parse(history.date ?? "0") <
                protoInt(tempChapter.lastModifiedAt))) {
          history = History(
            mangaId: manga.id,
            date: bkType != BackupType.neko
                ? "${protoInt(tempChapter.lastModifiedAt)}"
                : "${DateTime.now().millisecondsSinceEpoch - protoInt(tempChapter.dateUpload).abs()}",
            itemType: ItemType.manga,
            chapterId: chapter.id,
          )..chapter.value = chapter;
        }
      }
      _saveHistory(
        series: manga,
        itemType: ItemType.manga,
        fromChapters: history,
        entries: tempManga.history,
        chaptersByUrl: chaptersByUrl,
        merge: merge,
      );
    }
  });
  if (bkType == BackupType.aniyomi) {
    final backupAnime = BackupAniyomi.fromBuffer(content);
    final animeCategories = backupAnime.backupAnimeCategories.isNotEmpty
        ? backupAnime.backupAnimeCategories
        : backupAnime.legacyBackupAnimeCategories;
    final animeEntries = backupAnime.backupAnime.isNotEmpty
        ? backupAnime.backupAnime
        : backupAnime.legacyBackupAnime;
    final animeSources = backupAnime.backupAnimeSources.isNotEmpty
        ? backupAnime.backupAnimeSources
        : backupAnime.legacyBackupAnimeSources;
    final categoryByOrder = <int, Category>{};
    await restoreRepository.run(() {
      final existingAnimeCategories = merge
          ? categoryRepository.getByItemType(ItemType.anime)
          : <Category>[];
      for (var category in animeCategories) {
        final order = protoInt(category.order);
        final existing = existingAnimeCategories.firstWhereOrNull(
          (c) => c.name == category.name,
        );
        if (existing != null) {
          if (categoryDecisions[category.name] == false) continue;
          categoryByOrder[order] = existing;
          continue;
        }
        final cat = Category(
          name: category.name,
          forItemType: ItemType.anime,
          pos: order,
        );
        categoryRepository.putSync(cat);
        categoryByOrder[order] = cat;
      }
      final existingAnimeByLink = merge
          ? {
              for (var m in mangaRepository.getByItemType(ItemType.anime))
                if (m.link != null) m.link!: m,
            }
          : <String, Manga>{};
      for (var tempAnime in animeEntries) {
        final sourceId = protoInt(tempAnime.source);
        final categoryOrders = tempAnime.categories.map(protoInt).toSet();
        final newCategoryIds = categoryOrders
            .map((o) => categoryByOrder[o]?.id)
            .whereType<int>()
            .toList();
        final existingAnime = existingAnimeByLink[tempAnime.url];
        final Manga anime;
        final bool isNewAnime = existingAnime == null;
        if (existingAnime != null) {
          anime = existingAnime;
          anime.favorite = true;
          anime.categories = {...?anime.categories, ...newCategoryIds}.toList();
        } else {
          final originalSourceName =
              animeSources
                  .firstWhereOrNull((src) => protoInt(src.sourceId) == sourceId)
                  ?.name ??
              "Unknown";
          final boundSource = resolveSource(originalSourceName, ItemType.anime);
          anime = Manga(
            source: boundSource?.name ?? originalSourceName,
            author: tempAnime.author,
            artist: tempAnime.artist,
            genre: tempAnime.genre,
            imageUrl: tempAnime.thumbnailUrl,
            lang: boundSource?.lang ?? 'en',
            link: tempAnime.url,
            name: tempAnime.title,
            status: convertStatusFromTachiBk(tempAnime.status),
            description: tempAnime.description,
            categories: newCategoryIds,
            itemType: ItemType.anime,
            favorite: true,
            dateAdded: protoInt(tempAnime.dateAdded),
            lastUpdate: protoInt(tempAnime.lastModifiedAt),
            sourceId: boundSource?.id,
          );
        }
        mangaRepository.putSync(anime);
        final existingEpisodesByUrl = merge && !isNewAnime
            ? {
                for (var c in chapterRepository.getAllByMangaId(anime.id))
                  if (c.url != null) c.url!: c,
              }
            : <String, Chapter>{};
        final episodesByUrl = {...existingEpisodesByUrl};
        History? history;
        for (var tempEpisode in tempAnime.episodes) {
          if (existingEpisodesByUrl.containsKey(tempEpisode.url)) continue;
          final episode = Chapter(
            mangaId: anime.id!,
            name: tempEpisode.name,
            dateUpload: "${protoInt(tempEpisode.dateUpload)}",
            isBookmarked: tempEpisode.bookmark,
            isRead: tempEpisode.seen,
            lastPageRead: protoInt(tempEpisode.lastSecondSeen) != 0
                ? "${secondsToMillis(tempEpisode.lastSecondSeen)}"
                : "1",
            scanlator: tempEpisode.scanlator,
            url: tempEpisode.url,
          );
          chapterRepository.putSync(episode..manga.value = anime);
          episode.manga.saveSync();
          if (episode.url != null) episodesByUrl[episode.url!] = episode;
          if ((history == null ||
              int.parse(history.date ?? "0") <
                  protoInt(tempEpisode.lastModifiedAt))) {
            history = History(
              mangaId: anime.id,
              date: "${protoInt(tempEpisode.lastModifiedAt)}",
              itemType: ItemType.anime,
              chapterId: episode.id,
            )..chapter.value = episode;
          }
        }
        _saveHistory(
          series: anime,
          itemType: ItemType.anime,
          fromChapters: history,
          entries: tempAnime.history,
          chaptersByUrl: episodesByUrl,
          merge: merge,
        );
      }
    });
  }
  await restoreRepository.run(() {
    if (!merge) {
      downloadRepository.clearSync();
      updateRepository.clearSync();
      trackRepository.clearSync();
      trackRepository.clearPreferencesSync();
    }
  });
  _invalidateCommonState(ref);
}

/// Writes the series' History row. Mihon keeps the real reading time and
/// last-read date in [entries]; chapter lastModifiedAt is often 0 (Madomi),
/// so it only stands in when there are no entries. A merge over an existing
/// row keeps the larger time and the later date, so restoring the same
/// backup twice never double-counts.
void _saveHistory({
  required Manga series,
  required ItemType itemType,
  required History? fromChapters,
  required List<BackupHistory> entries,
  required Map<String, Chapter> chaptersByUrl,
  required bool merge,
}) {
  final summary = summarizeBackupHistory(entries);
  final lastReadMs = summary.lastReadMs;
  final latestUrl = lastReadMs == null
      ? null
      : entries.firstWhere((e) => protoInt(e.lastRead) == lastReadMs).url;
  final latestChapter = chaptersByUrl[latestUrl];

  final existing = merge
      ? historyRepository.findFirstByMangaId(series.id)
      : null;
  if (existing != null) {
    existing.readingTimeSeconds = max(
      existing.readingTimeSeconds ?? 0,
      summary.seconds,
    );
    final existingDate = int.tryParse(existing.date ?? '') ?? 0;
    if (lastReadMs != null && lastReadMs > existingDate) {
      existing.date = '$lastReadMs';
      if (latestChapter != null) {
        existing.chapterId = latestChapter.id;
        existing.chapter.value = latestChapter;
      }
    }
    historyRepository.putSync(existing);
    existing.chapter.saveSync();
    return;
  }

  var history = fromChapters;
  if (latestChapter != null) {
    history = History(
      mangaId: series.id,
      date: '$lastReadMs',
      itemType: itemType,
      chapterId: latestChapter.id,
    )..chapter.value = latestChapter;
  }
  if (history == null) return;
  if (lastReadMs != null) history.date = '$lastReadMs';
  if (summary.seconds > 0) history.readingTimeSeconds = summary.seconds;
  historyRepository.putSync(history);
  history.chapter.saveSync();
}

/// Total reading time (seconds) and latest read (epoch ms) of one series'
/// Mihon history entries. readDuration is in milliseconds.
({int seconds, int? lastReadMs}) summarizeBackupHistory(
  List<BackupHistory> entries,
) {
  var durationMs = 0;
  int? lastReadMs;
  for (final entry in entries) {
    durationMs += protoInt(entry.readDuration);
    final lastRead = protoInt(entry.lastRead);
    if (lastRead > 0 && (lastReadMs == null || lastRead > lastReadMs)) {
      lastReadMs = lastRead;
    }
  }
  return (seconds: durationMs ~/ 1000, lastReadMs: lastReadMs);
}

Settings _preserveDeviceLocalSettings(Settings incoming, Settings current) {
  // jrePath, extensionServerPath and androidProxyServer are deliberately NOT
  // preserved: a Mangayomi install on this same device points at the same JRE,
  // server JAR and proxy, and dropping them left the imported Extension Server
  // and proxy unconfigured. The remaining fields are genuinely per-device
  // (local folders, download destination) and must not be overwritten by a
  // backup.
  return incoming
    ..id = current.id
    ..localFolders = current.localFolders
    ..namedLocalFolders = current.namedLocalFolders
    ..downloadLocalFolderName = current.downloadLocalFolderName
    ..askDownloadDestination = current.askDownloadDestination;
}

void _invalidateCommonState(Ref ref) {
  // Now called after the restore's own transaction has already closed (see
  // the three call sites above), so this needs its own transaction too.
  ref.read(synchingProvider(syncId: 1).notifier).clearAllChangedParts(true);
  ref.invalidate(followSystemThemeStateProvider);
  ref.invalidate(themeModeStateProvider);
  ref.invalidate(blendLevelStateProvider);
  ref.invalidate(flexSchemeColorStateProvider);
  ref.invalidate(pureBlackDarkModeStateProvider);
  ref.invalidate(floatingNavigationBarStateProvider);
  ref.invalidate(l10nLocaleStateProvider);
  ref.invalidate(navigationOrderStateProvider);
  ref.invalidate(hideItemsStateProvider);
  ref.invalidate(extensionsRepoStateProvider(ItemType.manga));
  ref.invalidate(extensionsRepoStateProvider(ItemType.anime));
  ref.invalidate(extensionsRepoStateProvider(ItemType.novel));
  // Settings-backed providers cache their value at build, so a restored
  // androidProxyServer / extension-server path would otherwise only show after
  // a restart.
  ref.invalidate(androidProxyServerStateProvider);
  ref.invalidate(autoStartExtensionServerOnLaunchStateProvider);
  ref.read(routerCurrentLocationStateProvider.notifier).refresh();
}
