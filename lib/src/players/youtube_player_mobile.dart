// Copyright 2020 Sarbagya Dhaubanjar. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher.dart' as url_launcher;

import '../controller.dart';
import '../enums/player_state.dart';
import '../enums/youtube_error.dart';
import '../helpers/player_fragments.dart';
import '../meta_data.dart';
import '../player_value.dart';
import '../nav_diagnostic.dart';

/// A youtube player widget which interacts with the underlying webview inorder to play YouTube videos.
///
/// Use [YoutubePlayerIFrame] instead.
class RawYoutubePlayer extends StatefulWidget {
  /// The [YoutubePlayerController].
  final YoutubePlayerController controller;

  /// Which gestures should be consumed by the youtube player.
  ///
  /// It is possible for other gesture recognizers to be competing with the player on pointer
  /// events, e.g if the player is inside a [ListView] the [ListView] will want to handle
  /// vertical drags. The player will claim gestures that are recognized by any of the
  /// recognizers on this list.
  ///
  /// By default vertical and horizontal gestures are absorbed by the player.
  /// Passing an empty set will ignore the defaults.
  final Set<Factory<OneSequenceGestureRecognizer>>? gestureRecognizers;

  /// Creates a [RawYoutubePlayer] widget.
  const RawYoutubePlayer({
    Key? key,
    required this.controller,
    this.gestureRecognizers,
  }) : super(key: key);

  @override
  _MobileYoutubePlayerState createState() => _MobileYoutubePlayerState();
}

class _MobileYoutubePlayerState extends State<RawYoutubePlayer> with WidgetsBindingObserver {
  late final YoutubePlayerController controller;
  late final Completer<InAppWebViewController> _webController;
  PlayerState? _cachedPlayerState;
  bool _isPlayerReady = false;
  bool _onLoadStopCalled = false;
  late YoutubePlayerValue _value;

  @override
  void initState() {
    super.initState();
    _webController = Completer();
    controller = widget.controller;
    _value = controller.value;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        if (_cachedPlayerState != null && _cachedPlayerState == PlayerState.playing) {
          controller.play();
        }
        break;
      case AppLifecycleState.inactive:
        break;
      case AppLifecycleState.paused:
        _cachedPlayerState = controller.value.playerState;
        controller.pause();
        break;
      default:
    }
  }

  @override
  Widget build(BuildContext context) {
    return InAppWebView(
      key: ValueKey(controller.hashCode),
      initialData: InAppWebViewInitialData(
        data: player,
        baseUrl: WebUri.uri(_baseUrl),
        encoding: 'utf-8',
        mimeType: 'text/html',
      ),
      gestureRecognizers: _gestureRecognizers,
      initialOptions: InAppWebViewGroupOptions(
        crossPlatform: InAppWebViewOptions(
          userAgent: userAgent,
          mediaPlaybackRequiresUserGesture: false,
          transparentBackground: true,
          disableContextMenu: true,
          supportZoom: false,
          disableHorizontalScroll: false,
          disableVerticalScroll: false,
          useShouldOverrideUrlLoading: true,
        ),
        ios: IOSInAppWebViewOptions(
          allowsInlineMediaPlayback: true,
          allowsAirPlayForMediaPlayback: true,
          allowsPictureInPictureMediaPlayback: true,
        ),
        android: AndroidInAppWebViewOptions(
          useWideViewPort: false,
          useHybridComposition: controller.params.useHybridComposition,
        ),
      ),
      shouldOverrideUrlLoading: _decideNavigationActionPolicy,
      onWebViewCreated: (webController) {
        if (!_webController.isCompleted) {
          _webController.complete(webController);
        }
        controller.invokeJavascript = _callMethod;
        _addHandlers(webController);
      },
      onLoadStop: (_, __) {
        _onLoadStopCalled = true;
        if (_isPlayerReady) {
          _value = _value.copyWith(isReady: true);
          controller.add(_value);
        }
      },
      onConsoleMessage: (_, message) => log(message.message),
      onEnterFullscreen: (_) => controller.onEnterFullscreen?.call(),
      onExitFullscreen: (_) => controller.onExitFullscreen?.call(),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Uri get _baseUrl {
    return Uri.parse(
      controller.params.privacyEnhanced ? 'https://www.youtube-nocookie.com' : 'https://www.youtube.com',
    );
  }

  Set<Factory<OneSequenceGestureRecognizer>> get _gestureRecognizers {
    return widget.gestureRecognizers ??
        const {
          Factory<VerticalDragGestureRecognizer>(
            VerticalDragGestureRecognizer.new,
          ),
          Factory<HorizontalDragGestureRecognizer>(
            HorizontalDragGestureRecognizer.new,
          ),
        };
  }

  Future<void> _callMethod(String methodName) async {
    // dispose-guard: WebView, await askısı sırasında dispose edilmiş olabilir →
    // dispose sonrası evaluateJavascript "used after being disposed" crash'i
    // veriyordu (auto-advance/churn ile tetikleniyordu). Güvenli şekilde yut.
    if (!mounted) return;
    final webController = await _webController.future;
    if (!mounted) return;
    try {
      await webController.evaluateJavascript(source: methodName);
    } catch (_) {}
  }

  void _addHandlers(InAppWebViewController webController) {
    webController
      ..addJavaScriptHandler(
        handlerName: 'Ready',
        callback: (_) {
          _isPlayerReady = true;
          if (_onLoadStopCalled) {
            _value = _value.copyWith(isReady: true);
            controller.add(_value);
          }
        },
      )
      ..addJavaScriptHandler(
        handlerName: 'StateChange',
        callback: (args) {
          switch (args.first as int) {
            case -1:
              _value = _value.copyWith(
                playerState: PlayerState.unStarted,
                isReady: true,
              );
              break;
            case 0:
              _value = _value.copyWith(playerState: PlayerState.ended);
              break;
            case 1:
              _value = _value.copyWith(
                playerState: PlayerState.playing,
                hasPlayed: true,
                error: YoutubeError.none,
              );
              break;
            case 2:
              _value = _value.copyWith(playerState: PlayerState.paused);
              break;
            case 3:
              _value = _value.copyWith(playerState: PlayerState.buffering);
              break;
            case 5:
              _value = _value.copyWith(playerState: PlayerState.cued);
              break;
            default:
              throw Exception("Invalid player state obtained.");
          }
          controller.add(_value);
        },
      )
      ..addJavaScriptHandler(
        handlerName: 'PlaybackQualityChange',
        callback: (args) {
          _value = _value.copyWith(playbackQuality: args.first as String);
          controller.add(_value);
        },
      )
      ..addJavaScriptHandler(
        handlerName: 'PlaybackRateChange',
        callback: (args) {
          final num rate = args.first;
          _value = _value.copyWith(playbackRate: rate.toDouble());
          controller.add(_value);
        },
      )
      ..addJavaScriptHandler(
        handlerName: 'Errors',
        callback: (args) {
          _value = _value.copyWith(error: errorEnum(args.first as int));
          controller.add(_value);
        },
      )
      ..addJavaScriptHandler(
        handlerName: 'VideoData',
        callback: (args) {
          _value = _value.copyWith(
            metaData: YoutubeMetaData.fromRawData(args.first),
          );
          controller.add(_value);
        },
      )
      ..addJavaScriptHandler(
        handlerName: 'VideoTime',
        callback: (args) {
          final position = args.first * 1000;
          final num buffered = args.last;
          _value = _value.copyWith(
            position: Duration(milliseconds: position.floor()),
            buffered: buffered.toDouble(),
          );
          controller.add(_value);
        },
      );
  }

  Future<NavigationActionPolicy?> _decideNavigationActionPolicy(
    _,
    NavigationAction action,
  ) async {
    final uri = action.request.url;
    if (uri == null) return NavigationActionPolicy.CANCEL;

    final params = uri.queryParameters;
    final host = uri.host;

    youtubePlayerNavDiagnostic?.call(
      '[E9-nav] host=$host mainFrame=${action.isForMainFrame} '
      'gesture=${action.hasGesture} type=${action.navigationType} url=$uri',
    );

    // ── E9 (18 Eyl 2026) · ClickUp 123z74btt34, kabul kriteri 1 ──────────────
    // Gomulu player'dan DISA cikan YouTube baglantilari (logo, "YouTube'da izle",
    // kanal adi) WebView icinde acilmayacak; harici uygulamaya/tarayiciya gidecek.
    // Aksi halde App Store age-rating anketindeki "kisitlanmamis web erisimi"
    // sorusunun durust cevabi "evet" olur ve rating en ust banda cikar.
    //
    // OLCULDU - neden tam olarak bu kosul:
    //  - Embed iframe `privacyEnhanced: true` yuzunden `www.youtube-nocookie.com`
    //    authority'sinden yukleniyor (player_fragments.dart) -> bu filtreye TAKILMAZ,
    //    player auth'u bozulmaz, Error 150 geri gelmez.
    //  - `navigationType` yalniz iOS/macOS/Windows'ta dolu (platform_interface
    //    navigation_action.dart) -> Android'de null. Android'de `isForMainFrame`
    //    kullaniliyor: player'in kendi trafigi alt cerceve/XHR, ana cerceve degil.
    //  - `LaunchMode.externalApplication` SART: varsayilan `platformDefault` http(s)
    //    URL'i iOS'ta SFSafariViewController, Android'de Custom Tabs ile UYGULAMA
    //    ICINDE aciyor; task in-app browser'i acikca yasakliyor.
    if (_isYoutubeDestination(host) &&
        (action.isForMainFrame || action.navigationType == NavigationType.LINK_ACTIVATED)) {
      url_launcher.launchUrl(uri, mode: url_launcher.LaunchMode.externalApplication);
      return NavigationActionPolicy.CANCEL;
    }

    String? featureName;
    if (host.contains('facebook') || uri.host.contains('twitter')) {
      featureName = 'social';
    } else if (params.containsKey('feature')) {
      featureName = params['feature'];
    } else if (defaultTargetPlatform == TargetPlatform.iOS || defaultTargetPlatform == TargetPlatform.android) {
      // iOS'ta zaten ALLOW vardı; Android'de bu erken-ALLOW YOKTU → facebook/twitter
      // veya `feature` paramı taşımayan tüm navigasyonlar (YouTube embed iframe'i,
      // googlevideo videoplayback, iç yönlendirmeler) aşağıda CANCEL ediliyordu →
      // player auth tamamlanamıyor → Error 150 (sameAsNotEmbeddable) + videoplayback
      // onReceivedError. Android'i de iOS ile aynı şekilde ALLOW'a dahil et.
      // (Sosyal/feature dalları yukarıda yakalandığı için "tarayıcıda aç" davranışı korunur.)
      return NavigationActionPolicy.ALLOW;
    }

    switch (featureName) {
      case 'emb_title':
      case 'emb_rel_pause':
      case 'emb_rel_end':
        final videoId = params['v'];
        if (videoId != null) controller.load(videoId);
        break;
      case 'emb_logo':
      case 'social':
      case 'wl_button':
        url_launcher.launchUrl(uri, mode: url_launcher.LaunchMode.externalApplication);
        break;
    }

    return NavigationActionPolicy.CANCEL;
  }

  String get player => '''
    <!DOCTYPE html>
    <body>
         ${youtubeIFrameTag(controller)}
        <script>
            $initPlayerIFrame
            var player;
            var timerId;
            function onYouTubeIframeAPIReady() {
                player = new YT.Player('player', {
                	rel: 0,
                	modestbranding: 1,
                    events: {
                        onReady: function(event) { window.flutter_inappwebview.callHandler('Ready'); },
                        onStateChange: function(event) { sendPlayerStateChange(event.data); },
                        onPlaybackQualityChange: function(event) { window.flutter_inappwebview.callHandler('PlaybackQualityChange', event.data); },
                        onPlaybackRateChange: function(event) { window.flutter_inappwebview.callHandler('PlaybackRateChange', event.data); },
                        onError: function(error) { window.flutter_inappwebview.callHandler('Errors', error.data); }
                    },
                });
            }

            function sendPlayerStateChange(playerState) {
                clearTimeout(timerId);
                window.flutter_inappwebview.callHandler('StateChange', playerState);
                if (playerState == 1) {
                    startSendCurrentTimeInterval();
                    sendVideoData(player);
                }
            }

            function sendVideoData(player) {
                var videoData = {
                    'duration': player.getDuration(),
                    'title': player.getVideoData().title,
                    'author': player.getVideoData().author,
                    'videoId': player.getVideoData().video_id
                };
                window.flutter_inappwebview.callHandler('VideoData', videoData);
            }

            function startSendCurrentTimeInterval() {
                timerId = setInterval(function () {
                    window.flutter_inappwebview.callHandler('VideoTime', player.getCurrentTime(), player.getVideoLoadedFraction());
                }, 100);
            }

            $youtubeIFrameFunctions
        </script>
    </body>
  ''';

  String get userAgent => controller.params.desktopMode
      ? 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_14_6) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/77.0.3865.90 Safari/537.36'
      // [150-fix denemesi] UA spoof'u geri alındı: sahte "Chrome/120" UA, Sec-CH-UA'nın
      // bildirdiği gerçek WebView sürümü (v149) ile ÇELİŞİYORDU → ek bot/spoof sinyali.
      // iOS ile birebir aynı davranış için boş UA (WebView varsayılanı). Bu test
      // saf olarak origin/widget_referrer/referrerpolicy etkisini ölçer.
      : '';
}

/// E9: `youtube.com` / `youtu.be` ve alt alan adlari.
/// `youtube-nocookie.com` BILEREK disarida - gomulu player'in kendi kaynagi oradan
/// yukleniyor; buraya alinirsa player acilmaz (Error 150).
bool _isYoutubeDestination(String host) {
  final h = host.toLowerCase();
  return h == 'youtube.com' ||
      h.endsWith('.youtube.com') ||
      h == 'youtu.be' ||
      h.endsWith('.youtu.be');
}
