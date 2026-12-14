import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as glass;
import 'package:nirang/core/platform/native_models.dart';
import 'package:nirang/core/theme/app_theme.dart';
import 'package:nirang/core/widgets/live_liquid_glass.dart';
import 'package:nirang/core/localization/app_strings.dart';
import 'package:nirang/features/settings/per_app_proxy_screen.dart';
import 'package:nirang/features/vpn/app_controller.dart';

void main() {
  test('DNS defaults retain explicit preferences', () {
    const defaults = NativeSettings();
    expect(defaults.dnsServeStale, isTrue);
    expect(defaults.dnsParallelQuery, isFalse);
    expect(defaults.dnsValidateRegion, isFalse);
    expect(
      NativeSettings.fromMap({'dnsServeStale': false}).dnsServeStale,
      isFalse,
    );
  });
  testWidgets('Only measured ping above 250 ms turns yellow', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Builder(
          builder: (context) {
            expect(slowPingColor(context, null), isNull);
            for (final value in [150, 151, 199, 200, 249, 250]) {
              expect(slowPingColor(context, value), isNull);
            }
            for (final value in [251, 350, 799]) {
              expect(
                slowPingColor(context, value),
                context.semanticColors.warning,
              );
            }
            return const SizedBox();
          },
        ),
      ),
    );
  });
  for (final lite in [true, false]) {
    testWidgets(
      'App search, keyboard and mode in compact view, performance $lite',
      (tester) async {
        liveGlassReadyListenable.value = true;
        addTearDown(() => liveGlassReadyListenable.value = false);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 680);
        addTearDown(tester.view.reset);
        const channel = MethodChannel('dev.nirang.client/control');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'getInstalledApps'
              ? [
                  {'name': 'Test Alpha', 'packageName': 'sample.alpha'},
                  {'name': 'Test Beta', 'packageName': 'sample.beta'},
                  for (int i = 0; i < 30; i++)
                    {'name': 'Z App $i', 'packageName': 'sample.z$i'},
                ]
              : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [performanceModeProvider.overrideWithValue(lite)],
            child: MaterialApp(
              theme: lite ? AppTheme.light : AppTheme.dark,
              locale: Locale(lite ? 'en' : 'fa'),
              supportedLocales: AppStrings.supportedLocales,
              localizationsDelegates: const [
                AppStrings.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              home: const PerAppProxyScreen(
                settings: NativeSettings(perAppMode: 'selected'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(glass.ProgressiveBlur), findsNothing);
        expect(find.text('Test Alpha'), findsOneWidget);
        final haze = find.byKey(const ValueKey('per-app-header-fade'));
        final box =
            tester.widget<DecoratedBox>(haze).decoration as BoxDecoration;
        final colors = (box.gradient! as LinearGradient).colors;
        expect(colors.take(3).map((c) => c.a), everyElement(1.0));
        expect(colors.last.a, 0);
        expect(
          find.descendant(of: haze, matching: find.byType(BackdropFilter)),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('per-app-mode')), findsOneWidget);
        if (lite) {
          await tester.tap(find.byKey(const ValueKey('per-app-mode')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Exclude').last);
          await tester.pumpAndSettle();
          expect(find.textContaining('Exclude'), findsOneWidget);
        }
        final search = find.byKey(const ValueKey('per-app-search'));
        expect(tester.getRect(search).top, greaterThan(540));
        final drag = await tester.startGesture(const Offset(140, 420));
        await drag.moveBy(const Offset(0, -90));
        await tester.pump();
        expect(find.byType(glass.ProgressiveBlur), findsNothing);
        expect(find.byKey(const ValueKey('per-app-mode')), findsOneWidget);
        if (!lite) {
          final buttons = tester.widgetList<glass.GlassButton>(
            find.byType(glass.GlassButton),
          );
          expect(buttons, hasLength(2));
          for (final button in buttons) {
            expect(button.style, glass.GlassButtonStyle.filled);
            expect(button.useOwnLayer, isTrue);
            expect(button.quality, glass.GlassQuality.premium);
          }
        }
        await drag.up();
        await tester.pumpAndSettle();
        expect(find.byType(glass.ProgressiveBlur), findsNothing);
        await tester.enterText(search, 'BETA');
        final closed = tester.getRect(search).bottom;
        tester.view.viewInsets = const FakeViewPadding(bottom: 310);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 65));
        final moving = tester.getRect(search).bottom;
        expect(moving, lessThan(closed));
        await tester.pumpAndSettle();
        expect(moving, greaterThan(tester.getRect(search).bottom));
        expect(tester.getRect(search).bottom, lessThan(370));
        expect(find.text('Test Alpha'), findsNothing);
        expect(find.text('Test Beta'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.cancel_rounded));
        await tester.pumpAndSettle();
        expect(find.text('Test Alpha'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
