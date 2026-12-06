import 'dart:io';

import 'package:bot_toast/bot_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:yuri_reader/eval/model/m_bridge.dart';
import 'package:yuri_reader/modules/more/about/providers/check_for_update.dart';
import 'package:yuri_reader/modules/more/about/providers/download_file_screen.dart';
import 'package:yuri_reader/modules/more/about/providers/get_package_info.dart';
import 'package:yuri_reader/modules/more/about/providers/logs_state.dart';
import 'package:yuri_reader/modules/widgets/progress_center.dart';
import 'package:go_router/go_router.dart';
import 'package:yuri_reader/providers/l10n_providers.dart';
import 'package:yuri_reader/services/crash_report.dart';
import 'package:yuri_reader/utils/constant.dart';
import 'package:yuri_reader/utils/log/logger.dart';
import 'package:yuri_reader/utils/share.dart';
import 'package:share_plus/share_plus.dart';
import 'package:yuri_reader/services/external_browser.dart';

class AboutScreen extends ConsumerWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = l10nLocalizations(context);
    final checkForUpdates = ref.watch(checkForAppUpdatesProvider);
    final enableLogs = ref.watch(logsStateProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n!.about)),
      body: ref
          .watch(getPackageInfoProvider)
          .when(
            data: (data) => SingleChildScrollView(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 40),
                    child: Image.asset(
                      appIconAssets[2],
                      color: Theme.of(context).brightness == Brightness.light
                          ? Colors.black
                          : Colors.white,
                      fit: BoxFit.cover,
                      height: 100,
                    ),
                  ),
                  Column(
                    children: [
                      const Divider(),
                      ListTile(
                        onTap: () {},
                        title: Text(l10n.version),
                        subtitle: Text(
                          l10n.beta_version(data),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      SwitchListTile(
                        title: Text(l10n.check_for_app_updates),
                        value: checkForUpdates,
                        onChanged: (value) {
                          ref
                              .read(checkForAppUpdatesProvider.notifier)
                              .set(value);
                        },
                      ),
                      ListTile(
                        onTap: () async {
                          BotToast.showText(text: l10n.searching_for_updates);
                          try {
                            final updateInfo = await performManualUpdateCheck();
                            if (updateInfo != null) {
                              BotToast.showText(
                                text: l10n.new_update_available,
                              );
                              await Future.delayed(const Duration(seconds: 1));
                              if (context.mounted) {
                                showDialog(
                                  context: context,
                                  builder: (_) => DownloadFileScreen(
                                    updateAvailable: updateInfo,
                                  ),
                                );
                              }
                            } else {
                              BotToast.showText(
                                text: l10n.no_new_updates_available,
                              );
                            }
                          } catch (_) {
                            BotToast.showText(
                              text: l10n.no_new_updates_available,
                            );
                          }
                        },
                        title: Text(l10n.check_for_update),
                      ),
                      ListTile(
                        onTap: () => context.push('/openSourceLicenses'),
                        title: Text(context.l10n.open_source_licenses),
                        subtitle: Text(
                          context.l10n.open_source_licenses_subtitle,
                        ),
                      ),
                      ListTile(
                        onTap: () => context.push('/errorReports'),
                        title: Text(l10n.error_reports),
                        subtitle: Text(l10n.error_reports_subtitle),
                        trailing: CrashReports.reports.isEmpty
                            ? null
                            : Text('${CrashReports.reports.length}'),
                      ),
                      SwitchListTile(
                        title: Text(l10n.logs_on),
                        value: enableLogs,
                        onChanged: (value) async {
                          try {
                            await ref
                                .read(logsStateProvider.notifier)
                                .set(value);
                          } finally {
                            // Even if saving the switch failed, this session
                            // still gets its file.
                            if (value) {
                              await AppLogger.init(enabled: true);
                            } else {
                              await AppLogger.dispose();
                            }
                          }
                        },
                      ),
                      // Where the log is, so it can be found without the share
                      // sheet. Shown whether or not the switch is on.
                      FutureBuilder<String?>(
                        future: AppLogger.location(),
                        builder: (context, snapshot) {
                          final location = snapshot.data;
                          if (location == null) return const SizedBox.shrink();
                          return ListTile(
                            dense: true,
                            leading: const Icon(
                              Icons.description_outlined,
                              size: 18,
                            ),
                            title: Text(
                              location,
                              style: const TextStyle(fontSize: 12),
                            ),
                          );
                        },
                      ),
                      if (enableLogs)
                        ListTile(
                          onTap: () async {
                            final filePath = AppLogger.filePath;
                            final file = filePath == null
                                ? null
                                : File(filePath);
                            if (file != null && await file.exists()) {
                              if (context.mounted) {
                                final box =
                                    context.findRenderObject() as RenderBox?;
                                await shareOrCopy(
                                  ShareParams(
                                    files: [XFile(file.path)],
                                    text: "logs.txt",
                                    sharePositionOrigin:
                                        box!.localToGlobal(Offset.zero) &
                                        box.size,
                                  ),
                                );
                              }
                            } else {
                              botToast(l10n.no_app_logs);
                            }
                          },
                          title: Text(l10n.share_app_logs),
                        ),
                      ListTile(
                        onTap: () async {
                          try {
                            final info = await fetchLatestReleaseInfo();
                            if (context.mounted) {
                              showDialog(
                                context: context,
                                builder: (_) => DownloadFileScreen(
                                  updateAvailable: info,
                                  title: "What's new",
                                ),
                              );
                            }
                          } catch (_) {
                            BotToast.showText(
                              text: l10n.no_new_updates_available,
                            );
                          }
                        },
                        title: const Text("What's new"),
                      ),
                      // ListTile(
                      //   onTap: () {},
                      //   title: const Text('Help translation'),
                      // ),
                      // ListTile(
                      //   onTap: () {},
                      //   title: const Text('Privacy policy'),
                      // ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          _LinkWithSubtitle(
                            icon: FontAwesomeIcons.github,
                            color: Theme.of(context).brightness ==
                                    Brightness.light
                                ? Colors.black
                                : Colors.white,
                            subtitle: 'Yuri-Reader',
                            url: 'https://github.com/MenaHere/Yuri-Reader',
                          ),
                          _LinkWithSubtitle(
                            icon: FontAwesomeIcons.github,
                            color: Colors.green,
                            subtitle: 'Mangayomi',
                            url: 'https://github.com/kodjodevf/mangayomi',
                          ),
                          _LinkWithSubtitle(
                            icon: FontAwesomeIcons.github,
                            color: Colors.blue,
                            subtitle: 'MALSync',
                            url: 'https://github.com/MALSync/MALSync',
                          ),
                          _LinkWithSubtitle(
                            icon: FontAwesomeIcons.discord,
                            color: const Color(0xFF5865F2),
                            subtitle: 'Mangayomi community',
                            url: 'https://discord.com/invite/EjfBuYahsP',
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
            error: (error, stackTrace) => ErrorWidget(error),
            loading: () => const ProgressCenter(),
          ),
    );
  }
}

Future<void> _launchInBrowser(Uri url) async {
  if (!await ExternalBrowser.open(url.toString())) {
    throw 'Could not launch $url';
  }
}


/// A link icon with a small centered subtitle underneath.
class _LinkWithSubtitle extends StatelessWidget {
  final FaIconData icon;
  final Color? color;
  final String subtitle;
  final String url;
  const _LinkWithSubtitle({
    required this.icon,
    this.color,
    required this.subtitle,
    required this.url,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          onPressed: () => _launchInBrowser(Uri.parse(url)),
          icon: FaIcon(icon, color: color),
        ),
        Text(
          subtitle,
          style: const TextStyle(fontSize: 10),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}
