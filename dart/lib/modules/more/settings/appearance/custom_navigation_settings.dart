import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri_reader/modules/main_view/providers/tv_mode_provider.dart';
import 'package:yuri_reader/modules/more/settings/appearance/appearance_screen.dart';
import 'package:yuri_reader/modules/more/settings/reader/providers/reader_state_provider.dart';
import 'package:yuri_reader/providers/l10n_providers.dart';
import 'package:yuri_reader/utils/platform_utils.dart';

/// The names of the fork's own navigation items. `navigationItems` holds
/// upstream's; these are added here rather than there so the fork does not
/// have to carry a copy of that file to add one label.
const _extraNavigationLabels = <String, String>{
  '/malsync': 'MAL-Sync',
};

class CustomNavigationSettings extends ConsumerStatefulWidget {
  const CustomNavigationSettings({super.key});

  @override
  ConsumerState<CustomNavigationSettings> createState() =>
      _CustomNavigationSettingsState();
}

class _CustomNavigationSettingsState
    extends ConsumerState<CustomNavigationSettings> {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final navigationOrder = ref.watch(navigationOrderStateProvider);
    final hideItems = ref.watch(hideItemsStateProvider);
    final mergeLibraryNavMobile = ref.watch(mergeLibraryNavMobileStateProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.reorder_navigation)),
      body: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 15),
        child: ReorderableListView.builder(
          header: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              children: [
                if (isTv)
                  SwitchListTile(
                    value: ref.watch(animeOnlyTvModeProvider),
                    title: Text(context.l10n.anime_only_tv_layout),
                    subtitle: Text(context.l10n.anime_only_nav_subtitle),
                    onChanged: (value) {
                      ref.read(animeOnlyTvModeProvider.notifier).set(value);
                    },
                  ),
                SwitchListTile(
                  value: mergeLibraryNavMobile,
                  title: Text(context.l10n.merge_library_nav_mobile),
                  onChanged: (value) {
                    ref
                        .read(mergeLibraryNavMobileStateProvider.notifier)
                        .set(value);
                  },
                ),
              ],
            ),
          ),
          buildDefaultDragHandles: false,
          itemCount: navigationOrder.length,
          itemBuilder: (context, index) {
            final navigation = navigationOrder[index];
            return Row(
              key: Key('navigation_$navigation'),
              children: [
                ReorderableDragStartListener(
                  index: index,
                  child: const Icon(Icons.drag_handle),
                ),
                Expanded(
                  child: SwitchListTile(
                    key: Key(navigation),
                    dense: true,
                    value: !hideItems.contains(navigation),
                    onChanged:
                        [
                          "/more",
                          "/browse",
                        ].any((element) => element == navigation)
                        ? null
                        : (value) {
                            final temp = hideItems.toList();
                            if (!value && !hideItems.contains(navigation)) {
                              temp.add(navigation);
                            } else if (value) {
                              temp.remove(navigation);
                            }
                            ref.read(hideItemsStateProvider.notifier).set(temp);
                          },
                    title: Text(
                      navigationItems[navigation] ??
                          _extraNavigationLabels[navigation] ??
                          navigation,
                    ),
                  ),
                ),
              ],
            );
          },
          onReorderItem: (oldIndex, newIndex) {
            final reordered = navigationOrder.toList();
            if (oldIndex < newIndex) {
              final draggedItem = reordered[oldIndex];
              for (var i = oldIndex; i < newIndex - 1; i++) {
                reordered[i] = reordered[i + 1];
              }
              reordered[newIndex - 1] = draggedItem;
            } else {
              final draggedItem = reordered[oldIndex];
              for (var i = oldIndex; i > newIndex; i--) {
                reordered[i] = reordered[i - 1];
              }
              reordered[newIndex] = draggedItem;
            }
            ref.read(navigationOrderStateProvider.notifier).set(reordered);
          },
        ),
      ),
    );
  }
}
