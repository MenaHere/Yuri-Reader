import 'package:material_ui/material_ui.dart';
import 'package:yuri_reader/providers/l10n_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri_reader/models/track_preference.dart';
import 'package:yuri_reader/modules/more/settings/track/providers/track_providers.dart';
import 'package:yuri_reader/modules/more/widgets/dialog_actions.dart';
import 'package:yuri_reader/utils/constant.dart';

class TrackListile extends ConsumerWidget {
  final VoidCallback onTap;
  final int id;
  final List<TrackPreference> entries;
  final String? text;

  /// Opens the tracker's own settings page, when it has one. MAL-Sync does
  /// (its web app holds both the tracked list and the settings); the services
  /// do not, and then no button is shown.
  final VoidCallback? onSettings;
  const TrackListile({
    super.key,
    required this.onTap,
    required this.id,
    required this.entries,
    this.text,
    this.onSettings,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final bool isLogged = entries
        .where((element) => element.syncId == id)
        .isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        leading: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: trackInfos(id).$3,
          ),
          width: 60,
          height: 70,
          child: trackerIcon(id),
        ),
        trailing: (onSettings == null && !isLogged)
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Left of the green tick, where a tracker that has its own
                  // settings page shows it.
                  if (onSettings != null)
                    IconButton(
                      onPressed: onSettings,
                      tooltip: l10n.settings,
                      icon: const Icon(Icons.settings, size: 26),
                    ),
                  if (isLogged)
                    const Icon(Icons.check, size: 30, color: Colors.green),
                ],
              ),
        onTap: isLogged
            ? () => showLogOutDialog(
                context,
                serviceName: trackInfos(id).$2,
                onLogOut: () =>
                    ref.read(tracksProvider(syncId: id).notifier).logout(),
              )
            : onTap,
        // The tracker is always named: with only its logo to tell them apart,
        // a series' sheet listed the same "Add tracking" once per tracker.
        title: Text(trackInfos(id).$2),
        subtitle: text != null
            ? Text(text!, style: const TextStyle(fontSize: 13))
            : null,
      ),
    );
  }
}
