import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:yuri_reader/main.dart';
import 'package:yuri_reader/modules/more/settings/general/providers/general_state_provider.dart';
import 'package:yuri_reader/providers/l10n_providers.dart';
import 'package:yuri_reader/services/http/m_client.dart';
import 'package:yuri_reader/utils/constant.dart';
import 'package:yuri_reader/utils/global_style.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:share_plus/share_plus.dart';
import 'package:yuri_reader/utils/platform_utils.dart';
import 'package:yuri_reader/utils/share.dart';

class MangaWebView extends ConsumerStatefulWidget {
  final String url;
  final String title;
  const MangaWebView({super.key, required this.url, required this.title});

  @override
  ConsumerState<MangaWebView> createState() => _MangaWebViewState();
}

class _MangaWebViewState extends ConsumerState<MangaWebView> {
  MyInAppBrowser? browser;
  double _progress = 0;
  bool isNotWebviewWindow = false;
  bool _initialized = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    if (Platform.isLinux || Platform.isWindows) {
      _runWebViewDesktop();
    } else {
      setState(() {
        isNotWebviewWindow = true;
      });
    }
  }

  @override
  void dispose() {
    // Always stop the cookie poll, even if the route is popped externally
    // (e.g. router/back) without going through _popWebviewRoute — otherwise the
    // periodic timer keeps hitting a closed WebView and pins this State.
    _cookieTimer?.cancel();
    if (Platform.isLinux) {
      _closeDesktopWebview();
    } else {
      _closeBrowser();
    }
    super.dispose();
  }

  bool _browserClosed = false;

  /// Closes and disposes the Windows in-app browser at most once. It can be
  /// asked to close from three places for one teardown (the in-app close
  /// button, the native window's own close via onExit, and dispose()) —
  /// disposing twice crashes with "used after being disposed".
  void _closeBrowser() {
    if (_browserClosed) return;
    _browserClosed = true;
    if (browser != null && browser!.isOpened()) {
      browser!.close();
    }
    browser?.dispose();
  }

  Webview? _desktopWebview;
  Timer? _cookieTimer;
  bool _webviewClosed = false;
  bool _routePopped = false;

  /// Closes the native desktop WebView window at most once. On Linux the close
  /// can be triggered from three places for a single teardown (the in-app
  /// button, the `onClose` callback after the user closes the window, and
  /// `dispose()`). Closing more than once removes the WebView's FlView and then
  /// the GTK embedder paints the now-invalid view on the next frame → SIGSEGV.
  /// Guarding it keeps the app from aggravating that. See #752.
  void _closeDesktopWebview() {
    if (_webviewClosed) return;
    _webviewClosed = true;
    _desktopWebview?.close();
  }

  /// Pops this route at most once and stops the cookie poll.
  void _popWebviewRoute() {
    if (_routePopped) return;
    _routePopped = true;
    _cookieTimer?.cancel();
    if (mounted) {
      Navigator.pop(context);
    }
  }

  Future<void> _runWebViewDesktop() async {
    String? ua = ref.watch(userAgentStateProvider);
    if (ua == defaultUserAgent) {
      ua = null;
    }
    if (Platform.isLinux) {
      // The plugin's own title bar is a second Flutter engine, and tearing it
      // down when the window closes crashes the app, so it is turned off here
      // and the in-app toolbar above drives the window instead. Opened as a
      // child of this window and centred on it, so size it to cover the area
      // below the toolbar.
      final size = MediaQuery.sizeOf(context);
      _desktopWebview = await WebviewWindow.create(
        configuration: CreateConfiguration(
          title: widget.title,
          titleBarHeight: 0,
          windowWidth: (size.width - 64).round(),
          windowHeight: (size.height - 180).round(),
        ),
      );
      final navigating = _desktopWebview!.isNavigating;
      navigating.addListener(() {
        if (mounted) setState(() => _progress = navigating.value ? 0 : 1);
      });
      _desktopWebview!.setOnHistoryChangedCallback((canGoBack, canGoForward) {
        if (mounted) {
          setState(() {
            _canGoback = canGoBack;
            _canGoForward = canGoForward;
          });
        }
      });

      _cookieTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
        try {
          final cookieList = await _desktopWebview!.getAllCookies();
          final ua =
              await _desktopWebview!.evaluateJavaScript(
                "navigator.userAgent",
              ) ??
              "";
          final cookie = cookieList
              .map((e) => "${e.name}=${e.value}")
              .join(";");
          // Cookies are stored for the URL the source will fetch, not for
          // wherever the window has navigated to since.
          await MClient.setCookie(widget.url, ua, null, cookie: cookie);
          // location.href is the main frame's URL; the plugin's URL requests
          // also include iframes (ads, captchas). Results come back
          // JSON-encoded on Linux, quotes included.
          final href = await _desktopWebview!.evaluateJavaScript(
            "location.href",
          );
          final url = href == null ? null : jsonDecode(href) as String;
          if (mounted && url != null && url != 'about:blank' && url != _url) {
            setState(() => _url = url);
          }
        } catch (_) {}
      });
      _desktopWebview!
        ..setBrightness(Brightness.dark)
        ..launch(widget.url)
        ..onClose.whenComplete(() {
          // The native window has already closed itself; mark it so dispose()
          // doesn't try to close it again, then pop this route once.
          _webviewClosed = true;
          _popWebviewRoute();
        });
    } else {
      browser = MyInAppBrowser(
        context: context,
        controller: (controller) {
          _webViewController = controller;
        },
        onProgress: (progress) async {
          final canGoback = await _webViewController?.canGoBack();
          final canGoForward = await _webViewController?.canGoForward();
          final title = await _webViewController?.getTitle();
          final url = await _webViewController?.getUrl();
          if (mounted) {
            setState(() {
              _progress = progress / 100;
              _url = url.toString();
              _title = title!;
              _canGoback = canGoback ?? false;
              _canGoForward = canGoForward ?? false;
            });
          }
        },
        onExitCallback: () {
          // The native window has already torn itself down; mark it closed so
          // dispose() and the in-app close button don't try to close/dispose
          // it again, then pop this route once.
          _browserClosed = true;
          if (mounted) Navigator.pop(context);
        },
      );
      await browser!.openUrlRequest(
        urlRequest: URLRequest(url: WebUri(widget.url)),
        settings: InAppBrowserClassSettings(
          browserSettings: InAppBrowserSettings(
            presentationStyle: ModalPresentationStyle.POPOVER,
          ),
          webViewSettings: InAppWebViewSettings(
            isInspectable: kDebugMode,
            useShouldOverrideUrlLoading: true,
            userAgent: ua,
          ),
        ),
      );
    }
  }

  InAppWebViewController? _webViewController;
  late String _url = widget.url;
  late String _title = widget.title;
  bool _canGoback = false;
  bool _canGoForward = false;
  @override
  Widget build(BuildContext context) {
    final l10n = l10nLocalizations(context);
    // One toolbar for every platform. It drives the native webview window on
    // Linux, whose own title bar is a second Flutter engine that crashes the
    // app when it is torn down.
    return Material(
      child: SafeArea(
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, result) async {
            if (didPop) return;
            final canGoback = await _webViewController?.canGoBack();
            if (canGoback ?? false) {
              _webViewController?.goBack();
            } else if (context.mounted) {
              context.pop();
            }
          },
          child: Column(
            children: [
              SizedBox(
                height: AppBar().preferredSize.height,
                child: Row(
                  children: [
                    Expanded(
                      child: ListTile(
                        dense: true,
                        subtitle: Text(
                          _url,
                          style: const TextStyle(
                            fontSize: 10,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        title: Text(
                          _title,
                          style: const TextStyle(
                            overflow: TextOverflow.ellipsis,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        leading: IconButton(
                          onPressed: () {
                            if (Platform.isLinux) {
                              _closeDesktopWebview();
                              _popWebviewRoute();
                              return;
                            }
                            if (Platform.isWindows) {
                              _closeBrowser();
                            }
                            Navigator.pop(context);
                          },
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.arrow_back,
                        color: _canGoback
                            ? null
                            : Theme.of(context).disabledColor,
                      ),
                      onPressed: _canGoback
                          ? () {
                              if (Platform.isLinux) {
                                _desktopWebview?.back();
                              } else {
                                _webViewController?.goBack();
                              }
                            }
                          : null,
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.arrow_forward,
                        color: _canGoForward
                            ? null
                            : Theme.of(context).disabledColor,
                      ),
                      onPressed: _canGoForward
                          ? () {
                              if (Platform.isLinux) {
                                _desktopWebview?.forward();
                              } else {
                                _webViewController?.goForward();
                              }
                            }
                          : null,
                    ),
                    PopupMenuButton(
                      popUpAnimationStyle: popupAnimationStyle,
                      itemBuilder: (context) {
                        return [
                          PopupMenuItem<int>(
                            value: 0,
                            child: Text(l10n!.refresh),
                          ),
                          PopupMenuItem<int>(value: 1, child: Text(l10n.share)),
                          PopupMenuItem<int>(
                            value: 2,
                            child: Text(l10n.open_in_browser),
                          ),
                          PopupMenuItem<int>(
                            value: 3,
                            child: Text(l10n.clear_cookie),
                          ),
                        ];
                      },
                      onSelected: (value) async {
                        if (value == 0) {
                          if (Platform.isLinux) {
                            _desktopWebview?.reload();
                          } else {
                            _webViewController?.reload();
                          }
                        } else if (value == 1) {
                          final box = context.findRenderObject() as RenderBox?;
                          shareOrCopy(
                            ShareParams(
                              text: _url,
                              sharePositionOrigin:
                                  box!.localToGlobal(Offset.zero) & box.size,
                            ),
                          );
                        } else if (value == 2) {
                          // flutter_inappwebview has no Linux support.
                          if (Platform.isLinux) {
                            await launchUrl(
                              Uri.parse(_url),
                              mode: LaunchMode.externalApplication,
                            );
                          } else {
                            await InAppBrowser.openWithSystemBrowser(
                              url: WebUri(_url),
                            );
                          }
                        } else if (value == 3) {
                          if (Platform.isLinux) {
                            WebviewWindow.clearAll();
                          } else {
                            CookieManager.instance().deleteAllCookies();
                          }
                          MClient.deleteAllCookies(_url);
                        }
                      },
                    ),
                  ],
                ),
              ),
              _progress < 1.0
                  // The Linux webview only says whether it is loading.
                  ? LinearProgressIndicator(
                      value: Platform.isLinux ? null : _progress,
                    )
                  : Container(),
              if (isNotWebviewWindow)
                Expanded(
                  // Android's WebView drives its own d-pad focus once it
                  // has focus, but nothing here ever gave it any, so on a
                  // TV the remote could not reach into the page at all.
                  // That matters most for a Cloudflare challenge, which
                  // is the whole reason this screen exists. Autofocus it
                  // on TV so the keys land in the page rather than the
                  // toolbar.
                  child: Focus(
                    autofocus: isTv,
                    child: InAppWebView(
                      webViewEnvironment: webViewEnvironment,
                      onWebViewCreated: (controller) async {
                        _webViewController = controller;
                      },
                      onLoadStart: (controller, url) async {
                        setState(() {
                          _url = url.toString();
                        });
                      },
                      shouldOverrideUrlLoading:
                          (controller, navigationAction) async {
                            var uri = navigationAction.request.url!;
                            if (![
                              "http",
                              "https",
                              "file",
                              "chrome",
                              "data",
                              "javascript",
                              "about",
                            ].contains(uri.scheme)) {
                              if (await canLaunchUrl(uri)) {
                                await launchUrl(uri);
                                return NavigationActionPolicy.CANCEL;
                              }
                            }
                            return NavigationActionPolicy.ALLOW;
                          },
                      onLoadStop: (controller, url) async {
                        if (mounted) {
                          setState(() {
                            _url = url.toString();
                          });
                        }
                      },
                      onProgressChanged: (controller, progress) async {
                        if (mounted) {
                          setState(() {
                            _progress = progress / 100;
                          });
                        }
                      },
                      onUpdateVisitedHistory:
                          (controller, url, isReload) async {
                            final ua =
                                await controller.evaluateJavascript(
                                  source: "navigator.userAgent",
                                ) ??
                                "";
                            await MClient.setCookie(
                              url.toString(),
                              ua,
                              controller,
                            );
                            final canGoback = await controller.canGoBack();
                            final canGoForward = await controller
                                .canGoForward();
                            final title = await controller.getTitle();
                            if (mounted) {
                              setState(() {
                                _url = url.toString();
                                _title = title!;
                                _canGoback = canGoback;
                                _canGoForward = canGoForward;
                              });
                            }
                          },
                      initialUrlRequest: URLRequest(url: WebUri(widget.url)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class MyInAppBrowser extends InAppBrowser {
  BuildContext context;
  void Function(InAppWebViewController) controller;
  void Function(int) onProgress;
  void Function() onExitCallback;
  MyInAppBrowser({
    required this.context,
    required this.controller,
    required this.onProgress,
    required this.onExitCallback,
  }) : super(webViewEnvironment: webViewEnvironment);

  @override
  Future onBrowserCreated() async {
    controller.call(webViewController!);
  }

  @override
  void onProgressChanged(progress) {
    onProgress.call(progress);
  }

  @override
  void onExit() {
    onExitCallback.call();
  }

  @override
  void onLoadStop(url) async {
    if (webViewController != null) {
      final ua =
          await webViewController!.evaluateJavascript(
            source: "navigator.userAgent",
          ) ??
          "";
      await MClient.setCookie(url.toString(), ua, webViewController);
    }
  }

  @override
  Future<NavigationActionPolicy> shouldOverrideUrlLoading(
    navigationAction,
  ) async {
    var uri = navigationAction.request.url!;
    if (![
      "http",
      "https",
      "file",
      "chrome",
      "data",
      "javascript",
      "about",
    ].contains(uri.scheme)) {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri);
        return NavigationActionPolicy.CANCEL;
      }
    }
    return NavigationActionPolicy.ALLOW;
  }
}
