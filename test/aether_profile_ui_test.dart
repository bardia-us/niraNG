import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nirang/core/localization/app_strings.dart';
import 'package:nirang/core/platform/native_models.dart';
import 'package:nirang/core/theme/app_theme.dart';
import 'package:nirang/core/widgets/live_liquid_glass.dart';
import 'package:nirang/core/theme/app_scroll_behavior.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as glass;
import 'package:nirang/core/widgets/glass_dialog.dart';
import 'package:nirang/core/widgets/country_flag_badge.dart';
import 'package:nirang/features/servers/aether_profile_screen.dart';
import 'package:nirang/features/vpn/app_controller.dart';

class _Controller extends AppController {
  @override
  Future<AppSnapshot> build() async =>
      const AppSnapshot(settings: NativeSettings(performanceMode: true));
}

Future<void> _mount(
  WidgetTester tester, {
  ServerInfo? server,
  bool persian = false,
  bool performance = true,
  double bottomPadding = 0,
  double? keyboardInset,
  double textScale = 1,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appControllerProvider.overrideWith(_Controller.new),
        performanceModeProvider.overrideWithValue(performance),
      ],
      child: MaterialApp(
        scrollBehavior: const NirangScrollBehavior(reducedEffects: true),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: EdgeInsets.only(
              bottom:
                  (keyboardInset ?? MediaQuery.viewInsetsOf(context).bottom) > 0
                  ? 0
                  : bottomPadding,
            ),
            viewPadding: EdgeInsets.only(bottom: bottomPadding),
            viewInsets: keyboardInset == null
                ? null
                : EdgeInsets.only(bottom: keyboardInset),
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        theme: AppTheme.dark,
        locale: Locale(persian ? 'fa' : 'en'),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: const [
          AppStrings.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: AetherProfileScreen(server: server),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _reveal(WidgetTester tester, String key) async {
  await tester.scrollUntilVisible(
    find.byKey(ValueKey(key)),
    key == 'aether-mode' ? -180 : 180,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  final rect = tester.getRect(find.byKey(ValueKey(key)));
  if (rect.top < 70 && !key.contains('save') && !key.contains('prepare')) {
    await tester.drag(find.byType(Scrollable).first, Offset(0, 85 - rect.top));
    await tester.pumpAndSettle();
  }
}

void main() {
  const channel = MethodChannel('dev.nirang.client/control');
  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'getAetherProfile') {
            return {
              'id': 'sub',
              'name': 'Managed Aether',
              'values': {
                'mode': 'masque',
                'psiphon': 'chain',
                'scan': 'stealth',
              },
            };
          }
          if (call.method == 'getAetherEndpointSuggestion')
            return {
              'candidates': [
                {'endpoint': '162.159.199.65:443'},
                {'endpoint': '162.159.199.66:443'},
              ],
            };
          if (call.method == 'saveAetherProfile') return [];
          if (call.method == 'renewAetherIdentity') {
            return {'state': 'prepared'};
          }
          if (call.method == 'scanAetherDraft') {
            return {
              'state': 'ready',
              'scan': {'endpoint': '162.159.199.65:443'},
            };
          }
          return null;
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  testWidgets(
    'regional mode, multi-SNI and a saved endpoint reach the profile',
    (tester) async {
      await _mount(tester);
      Future<void> choose(String key, String text) async {
        await _reveal(tester, key);
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
        await tester.tap(find.text(text).last);
        await tester.pumpAndSettle();
      }

      await choose('aether-carrier', 'HTTP/3');
      await choose('aether-handshakeVia', 'Austria');
      await choose('aether-history', '162.159.199.66:443');
      await _reveal(tester, 'aether-masque-sni');
      await tester.enterText(
        find.byKey(const ValueKey('aether-masque-sni')),
        'one.example, two.example',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('aether-save')));
      await tester.pumpAndSettle();
      final values =
          (calls.singleWhere((c) => c.method == 'saveAetherProfile').arguments
                  as Map)['values']
              as Map;
      expect(values['handshakeVia'], 'AT');
      expect(values['endpoint'], '162.159.199.66:443');
      expect(values['masqueSni'], 'one.example, two.example');
    },
  );

  testWidgets('editable MASQUE SNI and Turbo reach draft scan and save', (
    tester,
  ) async {
    await _mount(tester);
    await _reveal(tester, 'aether-scan');
    await tester.tap(find.byKey(const ValueKey('aether-scan')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Turbo'));
    await tester.pumpAndSettle();

    const key = 'aether-masque-sni';
    final field = find.byKey(const ValueKey(key));
    await _reveal(tester, key);
    expect(tester.widget<TextFormField>(field).initialValue, 'chatgpt.com');
    await tester.enterText(field, 'alternative.example');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('aether-prepare')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('aether-save')));
    await tester.pumpAndSettle();

    for (final method in ['scanAetherDraft', 'saveAetherProfile']) {
      final arguments =
          calls.singleWhere((call) => call.method == method).arguments as Map;
      final values = arguments['values'] as Map;
      expect(values['scan'], 'turbo');
      expect(values['masqueSni'], 'alternative.example');
    }
  });

  testWidgets(
    'changing mode restores its own endpoint and saves bounded history',
    (tester) async {
      await _mount(tester);
      await _reveal(tester, 'aether-endpoint');
      await tester.enterText(
        find.byKey(const ValueKey('aether-endpoint')),
        '162.159.199.65:443',
      );
      await _reveal(tester, 'aether-mode');
      await tester.tap(find.byKey(const ValueKey('aether-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('WireGuard (WARP)'));
      await tester.pumpAndSettle();
      await _reveal(tester, 'aether-endpoint');
      expect(
        tester
            .widget<TextFormField>(
              find.byKey(const ValueKey('aether-endpoint')),
            )
            .controller!
            .text,
        isEmpty,
      );
      await tester.enterText(
        find.byKey(const ValueKey('aether-endpoint')),
        '188.114.96.1:2408',
      );
      await _reveal(tester, 'aether-mode');
      await tester.tap(find.byKey(const ValueKey('aether-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('MASQUE (Aether)'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('aether-save')));
      await tester.pumpAndSettle();
      final values =
          (calls.singleWhere((c) => c.method == 'saveAetherProfile').arguments
                  as Map)['values']
              as Map;
      expect(values['endpoint'], '162.159.199.65:443');
      expect(
        ((values['endpointHistory'] as Map)['wireguard'] as Map)['endpoint'],
        '188.114.96.1:2408',
      );
    },
  );

  testWidgets('region picker retains released drag and selects last country', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _mount(tester, persian: true);
    await tester.tap(find.byKey(const ValueKey('aether-psiphon')));
    await tester.pumpAndSettle();
    await _reveal(tester, 'aether-psiphonRegion');
    final formScroll = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    final formOffset = formScroll.position.pixels;
    await tester.tap(find.byKey(const ValueKey('aether-psiphonRegion')));
    await tester.pumpAndSettle();
    final dialog = find.byType(NirangAlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.byType(CountryFlagBadge)),
      findsWidgets,
    );
    final countries = tester.widget<ListView>(
      find.descendant(of: dialog, matching: find.byType(ListView)),
    );
    expect(countries.physics, isA<BouncingScrollPhysics>());
    for (var i = 0; i < 12; i++) {
      await tester.dragFrom(tester.getCenter(dialog), const Offset(0, -380));
      // Settling after pointer release catches the old snap-back to the top.
      await tester.pumpAndSettle();
    }
    expect(find.text('South Africa').hitTestable(), findsOneWidget);
    expect(formScroll.position.pixels, formOffset);
    await tester.tap(find.text('South Africa'));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('aether-psiphonRegion')),
        matching: find.text('South Africa'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'focused MASQUE SNI stays visible above the footer and keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);
      await _mount(tester, persian: true);
      const key = 'aether-masque-sni';
      await _reveal(tester, key);
      final field = find.byKey(const ValueKey(key));
      await tester.showKeyboard(field);
      tester.view.viewInsets = const FakeViewPadding(bottom: 320);
      await tester.pumpAndSettle();
      await tester.enterText(field, 'custom.example.org');
      await tester.pumpAndSettle();

      final list = find.byType(ListView);
      final save = find.byKey(const ValueKey('aether-save'));
      expect(tester.getRect(list).bottom, lessThan(tester.getRect(save).top));
      expect(tester.getRect(field).bottom, lessThan(tester.getRect(save).top));
      expect(field.hitTestable(), findsOneWidget);
      expect(find.text('custom.example.org'), findsOneWidget);
      final scroll = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      final initialOffset = scroll.position.pixels;
      await tester.dragFrom(
        tester.getRect(list).bottomCenter - const Offset(0, 18),
        const Offset(0, -85),
      );
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, greaterThan(initialOffset));
      expect(tester.takeException(), isNull);
    },
  );

  for (final keyboard in [0.0, 240.0]) {
    testWidgets('compact RTL Save clears navigation/keyboard inset $keyboard', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _mount(
        tester,
        persian: true,
        bottomPadding: 48,
        keyboardInset: keyboard,
      );
      await _reveal(tester, 'aether-save');
      // Scroll to the true end, so an accidental clipped button cannot pass.
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -2000));
      await tester.pumpAndSettle();
      final save = find.byKey(const ValueKey('aether-save'));
      final usableBottom = 640 - (keyboard > 0 ? keyboard : 48);
      expect(tester.getRect(save).bottom, lessThanOrEqualTo(usableBottom - 12));
      expect(save.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('five modes are available and draft scan fills an unsaved form', (
    tester,
  ) async {
    await _mount(tester);
    await tester.tap(find.byKey(const ValueKey('aether-mode')));
    await tester.pumpAndSettle();
    for (final label in [
      'MASQUE (Aether)',
      'WireGuard (WARP)',
      'WireGuard over MASQUE',
      'WARP-in-WARP',
      'MASQUE-in-MASQUE',
    ]) {
      expect(find.text(label), findsWidgets);
    }
    Navigator.of(tester.element(find.byType(NirangAlertDialog))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('aether-prepare')));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'scanAetherDraft'), hasLength(1));
    expect(calls.where((c) => c.method == 'saveAetherProfile'), isEmpty);
    await _reveal(tester, 'aether-endpoint');
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('aether-endpoint')))
          .controller!
          .text,
      '162.159.199.65:443',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact RTL endpoint help wraps fully at larger text size', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _mount(tester, persian: true, textScale: 1.3);
    await tester.pumpAndSettle();
    await _reveal(tester, 'aether-endpoint');
    final help = find.text(
      'برای انتخاب خودکار خالی بگذار. اسکن، فرم را پر می‌کند؛ ذخیره تغییرات را اعمال می‌کند.',
    );
    expect(help, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(help);
    expect(paragraph.didExceedMaxLines, isFalse);
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(
        baseOffset: 0,
        extentOffset: paragraph.text.toPlainText().length,
      ),
    );
    expect(boxes.map((box) => box.top).toSet().length, greaterThan(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact Persian editor expands with no layout overflow', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _mount(tester, persian: true);
    expect(
      Directionality.of(tester.element(find.byType(AetherProfileScreen))),
      TextDirection.rtl,
    );
    await tester.pumpAndSettle();
    await _reveal(tester, 'aether-endpoint');
    expect(tester.takeException(), isNull);
  });

  testWidgets('draft scan is visible and host endpoints are rejected', (
    tester,
  ) async {
    await _mount(tester);
    expect(find.byKey(const ValueKey('aether-prepare')), findsOneWidget);
    await tester.pumpAndSettle();
    await _reveal(tester, 'aether-endpoint');
    await tester.enterText(
      find.byKey(const ValueKey('aether-endpoint')),
      'example.com:443',
    );
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('aether-save')),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const ValueKey('aether-save')));
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'saveAetherProfile'), isEmpty);
    expect(find.text('Enter an IP:port or [IPv6]:port.'), findsOneWidget);
  });

  testWidgets('drag keeps header haze and compact translucent footer', (
    tester,
  ) async {
    liveGlassReadyListenable.value = true;
    addTearDown(() => liveGlassReadyListenable.value = false);
    await _mount(tester, performance: false);
    void expectLiveHeader() {
      expect(find.byType(glass.ProgressiveBlur), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('aether-header-fade')),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
      final button = tester.widget<glass.GlassButton>(
        find.byKey(const ValueKey('aether-glass-back')),
      );
      expect(button.style, glass.GlassButtonStyle.filled);
      expect(button.useOwnLayer, isTrue);
      expect(button.quality, glass.GlassQuality.premium);
    }

    expectLiveHeader();
    final drag = await tester.startGesture(const Offset(145, 395));
    await drag.moveBy(const Offset(0, -85));
    await tester.pump();
    expectLiveHeader();
    final header = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('aether-header-fade')),
    );
    final fade =
        (header.decoration as BoxDecoration).gradient! as LinearGradient;
    expect(fade.colors.take(3).map((c) => c.a), everyElement(1.0));
    expect(
      fade.colors.map((c) => c.a),
      orderedEquals((fade.colors.map((c) => c.a).toList()..sort()).reversed),
    );
    expect(fade.colors.last.a, 0);
    final footer = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('aether-compact-footer')),
    );
    final decoration = footer.decoration as BoxDecoration;
    expect(decoration.color!.a, lessThan(.6));
    expect(decoration.border, isNotNull);
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.byType(BackButtonIcon).hitTestable(), findsOneWidget);
  });

  testWidgets('performance editor keeps the painted haze without blur', (
    tester,
  ) async {
    await _mount(tester);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.extendBodyBehindAppBar, isTrue);
    final appbar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appbar.backgroundColor, Colors.transparent);
    expect(appbar.clipBehavior, Clip.none);
    final fade = find.byKey(const ValueKey('aether-header-fade'));
    final box = tester.widget<DecoratedBox>(fade).decoration as BoxDecoration;
    final gradient = box.gradient! as LinearGradient;
    expect(gradient.colors.last.a, 0);
    expect(gradient.colors.take(3).map((c) => c.a), everyElement(1.0));
    expect(gradient.colors[3].a, inExclusiveRange(0, 1));
    expect(
      tester.getRect(fade).bottom,
      greaterThan(tester.getRect(find.byType(AppBar)).bottom),
    );
    expect(find.byType(BackButtonIcon), findsOneWidget);
    expect(find.byType(glass.ProgressiveBlur), findsNothing);
    expect(find.byKey(const ValueKey('aether-footer-blur')), findsNothing);
  });

  testWidgets(
    'key renewal requires explicit confirmation and calls native once',
    (tester) async {
      const server = ServerInfo(
        id: 'local',
        name: 'Local',
        country: '',
        protocol: 'AETHER',
        transport: '',
        security: '',
        port: 0,
        selected: false,
        status: 'idle',
        profileKind: 'aether',
        origin: 'local',
      );
      await _mount(tester, server: server);
      await tester.pumpAndSettle();
      await _reveal(tester, 'aether-renew');
      await tester.tap(find.byKey(const ValueKey('aether-renew')));
      await tester.pumpAndSettle();
      expect(
        calls.where((call) => call.method == 'renewAetherIdentity'),
        isEmpty,
      );
      expect(
        find.textContaining('Other profiles using this mode share'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        calls.where((call) => call.method == 'renewAetherIdentity'),
        isEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('aether-renew')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Renew'));
      await tester.pumpAndSettle();
      final renew = calls.singleWhere(
        (call) => call.method == 'renewAetherIdentity',
      );
      expect((renew.arguments as Map)['id'], 'local');
      expect(find.text('Connection identity renewed.'), findsOneWidget);
    },
  );

  testWidgets('subscription preset is read-only until explicit local copy', (
    tester,
  ) async {
    const server = ServerInfo(
      id: 'sub',
      name: 'Managed Aether',
      country: '',
      protocol: 'AETHER',
      transport: '',
      security: '',
      port: 0,
      selected: false,
      status: 'idle',
      profileKind: 'aether',
    );
    await _mount(tester, server: server);
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('aether-name')))
          .enabled,
      isFalse,
    );
    expect(find.byKey(const ValueKey('aether-save')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('aether-create-copy')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextFormField>(find.byKey(const ValueKey('aether-name')))
          .enabled,
      isTrue,
    );
    await _reveal(tester, 'aether-save');
    await tester.tap(find.byKey(const ValueKey('aether-save')));
    await tester.pumpAndSettle();
    final saved = calls.singleWhere(
      (call) => call.method == 'saveAetherProfile',
    );
    expect((saved.arguments as Map)['id'], isNull);
    expect(((saved.arguments as Map)['values'] as Map)['scan'], 'verified');
  });

  testWidgets('leaving during key renewal cancels its native preparation', (
    tester,
  ) async {
    final renewal = Completer<Map<String, Object?>>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'getAetherProfile') {
            return {'name': 'Local', 'values': {}};
          }
          if (call.method == 'renewAetherIdentity') return renewal.future;
          if (call.method == 'cancelAetherPreparation') return true;
          return null;
        });
    const server = ServerInfo(
      id: 'local',
      name: 'Local',
      country: '',
      protocol: 'AETHER',
      transport: '',
      security: '',
      port: 0,
      selected: false,
      status: 'idle',
      profileKind: 'aether',
      origin: 'local',
    );
    await _mount(tester, server: server);
    await tester.pumpAndSettle();
    await _reveal(tester, 'aether-renew');
    await tester.tap(find.byKey(const ValueKey('aether-renew')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Renew'));
    await tester.pump();
    expect(
      calls.where((call) => call.method == 'renewAetherIdentity'),
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(
      calls.where((call) => call.method == 'cancelAetherPreparation'),
      hasLength(1),
    );
    renewal.complete({'state': 'prepared'});
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving an active preparation requests cancellation', (
    tester,
  ) async {
    final preparation = Completer<Map<String, Object?>>();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'getAetherProfile') {
            return {'name': 'Local', 'values': {}};
          }
          if (call.method == 'scanAetherDraft') return preparation.future;
          if (call.method == 'cancelAetherPreparation') return true;
          return null;
        });
    const server = ServerInfo(
      id: 'local',
      name: 'Local',
      country: '',
      protocol: 'AETHER',
      transport: '',
      security: '',
      port: 0,
      selected: false,
      status: 'idle',
      profileKind: 'aether',
      origin: 'local',
    );
    await _mount(tester, server: server);
    await _reveal(tester, 'aether-prepare');
    await tester.tap(find.byKey(const ValueKey('aether-prepare')));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(
      calls.where((call) => call.method == 'cancelAetherPreparation'),
      hasLength(1),
    );
    preparation.complete({'state': 'prepared'});
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  for (final endpoint in ['', '203.0.113.10:443']) {
    testWidgets('path action describes saved endpoint pin: $endpoint', (
      tester,
    ) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getAetherProfile') {
              return {
                'name': 'Local',
                'values': {'endpoint': endpoint},
              };
            }
            return null;
          });
      const server = ServerInfo(
        id: 'local',
        name: 'Local',
        country: '',
        protocol: 'AETHER',
        transport: '',
        security: '',
        port: 0,
        selected: false,
        status: 'idle',
        profileKind: 'aether',
        origin: 'local',
      );
      await _mount(tester, server: server);
      await _reveal(tester, 'aether-prepare');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('aether-prepare')),
          matching: find.text('Scan IP'),
        ),
        findsOneWidget,
      );
    });
  }
}
