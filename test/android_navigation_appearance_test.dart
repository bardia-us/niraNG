import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:nirang/core/widgets/glass_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as glass;
import 'package:nirang/core/interaction_feedback.dart';
import 'package:nirang/core/localization/app_strings.dart';
import 'package:nirang/core/platform/native_models.dart';
import 'package:nirang/core/theme/app_theme.dart';
import 'package:nirang/core/widgets/glass_surface.dart';
import 'package:nirang/core/widgets/clay_surface.dart';
import 'package:nirang/core/widgets/menu_activity.dart';
import 'package:nirang/core/widgets/whats_new_dialog.dart';
import 'package:nirang/core/registration/device_registration.dart';
import 'package:nirang/core/update_checker.dart';
import 'package:nirang/features/vpn/app_controller.dart';
import 'package:nirang/features/vpn/app_shell.dart';
import 'package:nirang/features/vpn/home_screen.dart';
import 'package:nirang/features/servers/servers_screen.dart';
import 'package:nirang/features/settings/settings_screen.dart';

class _NavigationController extends AppController {
  _NavigationController({
    this.feedbackMode = 'off',
    this.whatsNew = false,
    this.performanceMode = false,
    this.pendingClaim,
  });

  final String feedbackMode;
  final bool whatsNew;
  final bool performanceMode;
  final Future<void>? pendingClaim;
  bool _claimedWhatsNew = false;

  @override
  Future<bool> claimWhatsNew() async {
    if (_claimedWhatsNew) return false;
    _claimedWhatsNew = true;
    await pendingClaim;
    return true;
  }

  @override
  Future<AppSnapshot> build() async => AppSnapshot(
    appVersion: '1.2.5',
    appBuild: 4059,
    whatsNewSeenBuild: whatsNew ? 4058 : 4059,
    whatsNewUpgradeFromBuild: whatsNew ? 4058 : 0,
    settings: NativeSettings(
      performanceMode: performanceMode,
      performanceModePrompted: true,
      feedbackMode: feedbackMode,
    ),
  );
}

class _PendingClient implements HttpClient {
  final pending = Completer<HttpClientRequest>();
  bool closed = false;
  @override
  Future<HttpClientRequest> getUrl(Uri url) => pending.future;
  @override
  void close({bool force = false}) {
    closed = force;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Future<void> _mountShell(
  WidgetTester tester, {
  String feedbackMode = 'off',
  Size? reportedViewport,
  bool whatsNew = false,
  Locale locale = const Locale('en'),
  bool performanceMode = false,
  Future<void>? pendingClaim,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appControllerProvider.overrideWith(
          () => _NavigationController(
            feedbackMode: feedbackMode,
            whatsNew: whatsNew,
            performanceMode: performanceMode,
            pendingClaim: pendingClaim,
          ),
        ),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        locale: locale,
        supportedLocales: const [Locale('en'), Locale('fa')],
        builder: reportedViewport == null
            ? null
            : (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(size: reportedViewport),
                child: child!,
              ),
        localizationsDelegates: const [
          AppStrings.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const AppShell(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('startup notes open ready while GitHub is still pending', (
    tester,
  ) async {
    rootBundle.evict('assets/release_notes/1.2.5.md');
    final client = _PendingClient();
    startupNetworkReady.value = true;
    addTearDown(() => startupNetworkReady.value = false);
    await HttpOverrides.runZoned(() async {
      await _mountShell(tester, whatsNew: true);
      expect(client.pending.isCompleted, isFalse);
      final dialog = find.byType(WhatsNewDialog);
      expect(dialog, findsOneWidget);
      expect(
        ModalRoute.of(tester.element(dialog))!.animation!.isCompleted,
        isTrue,
      );
      expect(find.text('Loading release notes…'), findsNothing);
      expect(find.text('Got it').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Got it'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Servers').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller!.page,
        1,
      );
      client.pending.completeError(const SocketException('offline'));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }, createHttpClient: (_) => client);
  });

  testWidgets('startup notes wait until an early Servers tap finishes', (
    tester,
  ) async {
    rootBundle.evict('assets/release_notes/1.2.5.md');
    final client = _PendingClient();
    final claim = Completer<void>();
    startupNetworkReady.value = true;
    addTearDown(() => startupNetworkReady.value = false);
    await HttpOverrides.runZoned(() async {
      await _mountShell(tester, whatsNew: true, pendingClaim: claim.future);
      await tester.tap(find.text('Servers').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
      claim.complete();
      await tester.pump();
      expect(find.byType(WhatsNewDialog), findsNothing);
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller!.page,
        1,
      );
      expect(find.byType(WhatsNewDialog), findsOneWidget);
      await tester.tap(find.text('Close'));
      client.pending.completeError(const SocketException('offline'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }, createHttpClient: (_) => client);
  });
  testWidgets(
    'interrupted tab motion reconciles selection and accepts a retry',
    (tester) async {
      await _mountShell(tester);
      await tester.tap(find.text('Servers').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));
      final controller = tester
          .widget<PageView>(find.byType(PageView))
          .controller!;
      controller.jumpToPage(0);
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        controller.page!.round(),
      );
      await tester.tap(find.text('Servers').last);
      await tester.pumpAndSettle();
      expect(controller.page, 1);
    },
  );
  testWidgets('startup popup cannot strand a selected Servers tab on Home', (
    tester,
  ) async {
    await _mountShell(tester);
    await tester.tap(find.text('Servers').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));
    final lease = MenuActivity.begin();
    await tester.pumpAndSettle();
    MenuActivity.end(lease);
    await tester.pumpAndSettle();
    final pager = tester.widget<PageView>(find.byType(PageView));
    expect(pager.controller!.page, 1);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
  });
  testWidgets('non-overlapping shell blur panels share a pristine input', (
    tester,
  ) async {
    await _mountShell(tester);
    final top = find
        .descendant(
          of: find.byType(AppBar),
          matching: find.byType(FrostedSurface),
        )
        .first;
    final bottom = find.byKey(const ValueKey('navigation-dock-backdrop'));
    final topFilter = tester.widget<BackdropFilter>(
      find.descendant(of: top, matching: find.byType(BackdropFilter)).first,
    );
    final bottomFilter = tester.widget<BackdropFilter>(
      find.descendant(of: bottom, matching: find.byType(BackdropFilter)).first,
    );
    expect(topFilter.backdropGroupKey, isNotNull);
    expect(bottomFilter.backdropGroupKey, same(topFilter.backdropGroupKey));
    expect(tester.getRect(top).overlaps(tester.getRect(bottom)), isFalse);
    expect(tester.widget<FrostedSurface>(top).sigma, 8);
    expect(tester.widget<FrostedSurface>(bottom).sigma, 8);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'compact shell does not group blur panels with touching sampling margins',
    (tester) async {
      // Exercise the viewport guard without overflowing unrelated Home content.
      await _mountShell(tester, reportedViewport: const Size(800, 180));
      final top = find
          .descendant(
            of: find.byType(AppBar),
            matching: find.byType(FrostedSurface),
          )
          .first;
      final bottom = find.byKey(const ValueKey('navigation-dock-backdrop'));
      expect(tester.widget<FrostedSurface>(top).backdropKey, isNull);
      expect(tester.widget<FrostedSurface>(bottom).backdropKey, isNull);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('Home isolates row repaints without a shared optical owner', (
    tester,
  ) async {
    await _mountShell(tester);
    final list = tester.widget<ListView>(
      find.descendant(
        of: find.byType(HomeScreen),
        matching: find.byType(ListView),
      ),
    );
    final delegate = list.childrenDelegate as SliverChildListDelegate;
    expect(
      delegate.addRepaintBoundaries,
      isTrue,
      reason: 'Painted cards keep async flag/traffic changes local to the row',
    );
  });
  testWidgets('Servers app bar transmits the backdrop just like Home', (
    tester,
  ) async {
    await _mountShell(tester);
    Color topTint() => tester
        .widget<ColoredBox>(
          find
              .descendant(
                of: find.byType(AppBar),
                matching: find.byType(ColoredBox),
              )
              .first,
        )
        .color;
    final home = topTint();
    await tester.tap(find.text('Servers').last);
    await tester.pumpAndSettle();
    expect(topTint(), home);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(BackdropFilter),
      ),
      findsOneWidget,
      reason:
          'Servers must not silently switch its ordinary app bar to an opaque grey surface',
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'released page reaches destination without a long settling tail',
    (tester) async {
      await _mountShell(tester);
      final pager = tester.widget<PageView>(find.byType(PageView));
      final physics = pager.physics!;
      final simulation = physics.createBallisticSimulation(
        FixedScrollMetrics(
          minScrollExtent: 0,
          maxScrollExtent: 800,
          pixels: 320,
          viewportDimension: 400,
          axisDirection: AxisDirection.right,
          devicePixelRatio: 3,
        ),
        0,
      )!;
      var previous = 320.0;
      for (var frame = 1; frame <= 48; frame++) {
        final position = simulation.x(frame / 120);
        expect(position, greaterThanOrEqualTo(previous));
        expect(position, lessThanOrEqualTo(400));
        previous = position;
      }
      expect(simulation.x(.4), closeTo(400, .06));
      expect(physics.minFlingDistance, 32);
      expect(physics.minFlingVelocity, 650);
    },
  );
  testWidgets('pager refreshes only glass on intersecting retained pages', (
    tester,
  ) async {
    await _mountShell(tester);
    await tester.tap(find.text('Servers').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    glass.GlassMotionSync syncFor(Type page) =>
        tester.widget<glass.GlassMotionSync>(
          find.ancestor(
            of: find.byType(page, skipOffstage: false),
            matching: find.byType(glass.GlassMotionSync, skipOffstage: false),
          ),
        );
    expect(syncFor(HomeScreen).shouldRefresh?.call(), isFalse);
    expect(syncFor(ServersScreen).shouldRefresh?.call(), isFalse);
    expect(syncFor(SettingsScreen).shouldRefresh?.call(), isTrue);
    await tester.tap(find.text('Servers').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(syncFor(HomeScreen).shouldRefresh?.call(), isFalse);
    expect(syncFor(ServersScreen).shouldRefresh?.call(), isTrue);
    expect(syncFor(SettingsScreen).shouldRefresh?.call(), isTrue);
    await tester.pumpAndSettle();
    expect(syncFor(ServersScreen).shouldRefresh?.call(), isTrue);
    expect(syncFor(SettingsScreen).shouldRefresh?.call(), isFalse);
    await tester.tap(find.text('Home').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(syncFor(HomeScreen).shouldRefresh?.call(), isFalse);
    expect(syncFor(ServersScreen).shouldRefresh?.call(), isTrue);
    expect(syncFor(SettingsScreen).shouldRefresh?.call(), isFalse);
    await tester.pump(const Duration(milliseconds: 40));
    expect(syncFor(HomeScreen).shouldRefresh?.call(), isFalse);
    expect(syncFor(ServersScreen).shouldRefresh?.call(), isTrue);
    expect(syncFor(SettingsScreen).shouldRefresh?.call(), isTrue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('startup GitHub request closes its client at seven seconds', (
    tester,
  ) async {
    final client = _PendingClient();
    await HttpOverrides.runZoned(() async {
      final result = const GitHubUpdateChecker(
        requestTimeout: Duration(seconds: 7),
      ).check('1.2.0');
      final completed = expectLater(result, throwsA(isA<TimeoutException>()));
      await tester.pump(const Duration(milliseconds: 6999));
      expect(client.closed, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await completed;
      expect(client.closed, isTrue);
      client.pending.completeError(const SocketException('closed'));
      await tester.pump();
    }, createHttpClient: (_) => client);
  });
  testWidgets('startup update completion cannot read a disposed shell', (
    tester,
  ) async {
    final client = _PendingClient();
    await HttpOverrides.runZoned(() async {
      startupNetworkReady.value = true;
      await _mountShell(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      client.pending.completeError(const SocketException('offline'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }, createHttpClient: (_) => client);
    startupNetworkReady.value = false;
  });
  testWidgets('last two pixels finish naturally without an early page jump', (
    tester,
  ) async {
    await _mountShell(tester);
    await tester.tap(find.text('Servers').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 230));
    // Exercise the small ease-out tail without waiting all 240ms.
    final pager = tester.widget<PageView>(find.byType(PageView));
    expect(pager.controller!.position.isScrollingNotifier.value, isTrue);
    expect(pager.controller!.page, lessThan(1));
    expect(pager.controller!.page, greaterThan(.99));
    final previous = pager.controller!.page!;
    await tester.pump(const Duration(milliseconds: 5));
    expect(pager.controller!.page, greaterThan(previous));
    expect(pager.controller!.page, lessThan(1));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'destination is touchable after 80 percent while animation still moves',
    (tester) async {
      await _mountShell(tester);
      await tester.tap(find.text('Servers').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 105));
      final pager = tester.widget<PageView>(find.byType(PageView));
      expect(pager.controller!.page, greaterThan(.8));
      expect(pager.controller!.page, lessThan(.99));
      expect(pager.controller!.position.isScrollingNotifier.value, isTrue);
      final viewport = find
          .descendant(
            of: find.byType(PageView),
            matching: find.byType(Viewport),
          )
          .first;
      final ignore = find
          .ancestor(of: viewport, matching: find.byType(IgnorePointer))
          .first;
      expect(
        tester.renderObject<RenderIgnorePointer>(ignore).ignoring,
        isFalse,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'a destination setting really opens during the unlocked animation tail',
    (tester) async {
      await _mountShell(tester);
      await tester.tap(find.text('Settings').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      final pager = tester.widget<PageView>(find.byType(PageView));
      expect(pager.controller!.page, greaterThan(1.8));
      expect(pager.controller!.position.isScrollingNotifier.value, isTrue);
      expect(find.text('Connection mode').hitTestable(), findsOneWidget);
      await tester.tap(find.text('Connection mode'));
      await tester.pumpAndSettle();
      expect(find.byType(NirangAlertDialog), findsOneWidget);
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  test('OLED canvas stays black with full visual effects', () {
    final theme = AppTheme.forSettings(
      brightness: Brightness.dark,
      reducedEffects: false,
      accentColor: 'rose',
      darkCanvas: 'oled',
    );
    final background = NirangVisualEffects.shellBackground(
      theme,
      reducedEffects: false,
    );
    expect(background.color, Colors.black);
    expect(background.gradient, isNull);
  });
  testWidgets('interrupting an unlocked tail locks the next transition again', (
    tester,
  ) async {
    await _mountShell(tester);
    await tester.tap(find.text('Servers').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 105));
    await tester.tap(find.text('Settings').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 25));
    final viewport = find
        .descendant(of: find.byType(PageView), matching: find.byType(Viewport))
        .first;
    final ignore = find
        .ancestor(of: viewport, matching: find.byType(IgnorePointer))
        .first;
    expect(tester.renderObject<RenderIgnorePointer>(ignore).ignoring, isTrue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('tab button moves through intermediate horizontal frames', (
    tester,
  ) async {
    await _mountShell(tester);
    await tester.tap(find.text('Settings').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(PageView), findsOneWidget);
    final pager = tester.widget<PageView>(find.byType(PageView));
    expect(pager.controller!.page, greaterThan(0));
    expect(pager.controller!.page, lessThan(2));
    await tester.pumpAndSettle();
    expect(pager.controller!.page, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'tab transition keeps shader pages live without detached snapshots',
    (tester) async {
      await _mountShell(tester);
      final cache = find.descendant(
        of: find.byType(PageView),
        matching: find.byType(SnapshotWidget),
      );
      expect(cache, findsNothing);
      await tester.tap(find.text('Servers').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(cache, findsNothing);
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(PageView)),
      );
      await gesture.moveBy(const Offset(-300, 0));
      await tester.pump();
      expect(cache, findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('vertical list drag does not switch the active tab', (
    tester,
  ) async {
    await _mountShell(tester);
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(PageView), const Offset(-50, -220));
    await tester.pumpAndSettle();
    final pager = tester.widget<PageView>(find.byType(PageView));
    expect(pager.controller!.page, 2);
    expect(
      tester
          .widgetList<SnapshotWidget>(
            find.descendant(
              of: find.byType(PageView),
              matching: find.byType(SnapshotWidget),
            ),
          )
          .every((page) => !page.controller.allowSnapshotting),
      isTrue,
    );
  });

  testWidgets(
    'interrupted transitions preserve final tab and can dispose safely',
    (tester) async {
      await _mountShell(tester);
      await tester.tap(find.text('Settings').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Home').last);
      await tester.pumpAndSettle();
      final pager = tester.widget<PageView>(find.byType(PageView));
      expect(pager.controller!.page, 0);
      expect(
        tester
            .widgetList<SnapshotWidget>(
              find.descendant(
                of: find.byType(PageView),
                matching: find.byType(SnapshotWidget),
              ),
            )
            .every((page) => !page.controller.allowSnapshotting),
        isTrue,
      );
      await tester.tap(find.text('Servers').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'horizontal swipe selects the adjacent page but an open popup blocks it',
    (tester) async {
      await _mountShell(tester);
      MenuActivity.isOpen.value = true;
      addTearDown(() => MenuActivity.isOpen.value = false);
      await tester.pump();
      await tester.drag(find.byType(PageView), const Offset(-600, 0));
      await tester.pumpAndSettle();
      final pager = tester.widget<PageView>(find.byType(PageView));
      expect(pager.controller!.page, 0);
      MenuActivity.isOpen.value = false;
      await tester.pump();
      await tester.drag(find.byType(PageView), const Offset(-600, 0));
      await tester.pumpAndSettle();
      expect(pager.controller!.page, 1);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        1,
      );
    },
  );

  testWidgets('short slow horizontal drag settles back on the current page', (
    tester,
  ) async {
    await _mountShell(tester);
    await tester.timedDrag(
      find.byType(PageView),
      const Offset(-70, 0),
      const Duration(milliseconds: 700),
    );
    await tester.pumpAndSettle();
    final pager = tester.widget<PageView>(find.byType(PageView));
    expect(pager.controller!.page, 0);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      0,
    );
  });

  testWidgets('bottom tab tap is blocked until the open menu has closed', (
    tester,
  ) async {
    await _mountShell(tester);
    MenuActivity.isOpen.value = true;
    addTearDown(() => MenuActivity.isOpen.value = false);
    await tester.pump();
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    final pager = tester.widget<PageView>(find.byType(PageView));
    expect(pager.controller!.page, 0);
    MenuActivity.isOpen.value = false;
    await tester.pump();
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    expect(pager.controller!.page, 2);
  });

  testWidgets('settings expansion and list offset survive leaving the page', (
    tester,
  ) async {
    await _mountShell(tester);
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Theme & Appearance'),
      240,
      scrollable: find
          .descendant(
            of: find.byType(PageView),
            matching: find.byType(Scrollable),
          )
          .last,
    );
    // A newly visible title can have only its top pixels inside the viewport.
    // Put its full tap target above the reserved floating dock before tapping.
    await tester.drag(find.byType(SettingsScreen), const Offset(0, -100));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Theme & Appearance'));
    await tester.pumpAndSettle();
    final setting = find.text('Dark background');
    await tester.ensureVisible(setting);
    await tester.pumpAndSettle();
    final position = tester.getTopLeft(setting);
    await tester.tap(find.text('Home').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings').last);
    await tester.pumpAndSettle();
    expect(find.text('Dark background'), findsOneWidget);
    expect(tester.getTopLeft(setting), position);
  });

  testWidgets(
    'dark background picker fits its three options without a scroll container',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _mountShell(tester);
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Theme & Appearance'),
        240,
        scrollable: find
            .descendant(
              of: find.byType(PageView),
              matching: find.byType(Scrollable),
            )
            .last,
      );
      await tester.tap(find.text('Theme & Appearance'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Dark background'));
      await tester.tap(find.text('Dark background'));
      await tester.pumpAndSettle();
      final dialog = find.byType(Dialog);
      expect(
        find.descendant(of: dialog, matching: find.byType(ListTile)),
        findsNWidgets(3),
      );
      expect(
        find.descendant(of: dialog, matching: find.byType(Scrollable)),
        findsNothing,
      );
      expect(
        tester
            .getSize(
              find.descendant(of: dialog, matching: find.byType(GlassSurface)),
            )
            .height,
        lessThan(360),
      );
      expect(MenuActivity.isOpen.value, isTrue);
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(MenuActivity.isOpen.value, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  for (final choice in ['Language', 'Interaction feedback', 'Theme']) {
    testWidgets('$choice picker does not scroll when its options fit', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _mountShell(tester);
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Theme & Appearance'),
        240,
        scrollable: find
            .descendant(
              of: find.byType(PageView),
              matching: find.byType(Scrollable),
            )
            .last,
      );
      await tester.tap(find.text('Theme & Appearance'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(choice));
      await tester.pumpAndSettle();
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(Scrollable),
        ),
        findsNothing,
      );
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'each tab change emits one navigation cue and repeated selected tap stays quiet',
    (tester) async {
      final calls = <String>[];
      const channel = MethodChannel('dev.nirang.client/feedback');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await _mountShell(tester, feedbackMode: 'haptic');
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      expect(calls, ['playNavigation']);
      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      expect(calls, ['playNavigation']);
      await tester.drag(find.byType(PageView), const Offset(600, 0));
      await tester.pumpAndSettle();
      expect(calls, ['playNavigation', 'playNavigation']);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        1,
      );
    },
  );

  for (final locale in [const Locale('en'), const Locale('fa')]) {
    testWidgets('dock glass follows drag in ${locale.languageCode}', (
      tester,
    ) async {
      await _mountShell(tester, locale: locale);
      final dock = find.byType(NavigationBar);
      final tabs = find.descendant(
        of: dock,
        matching: find.byType(NavigationDestination),
      );
      final indicator = find.byKey(const ValueKey('navigation-glass-lens'));
      final home = tester.getCenter(tabs.at(0));
      final settings = tester.getCenter(tabs.at(2));
      expect(tester.getCenter(indicator).dx, closeTo(home.dx, 1));

      final gesture = await tester.startGesture(home);
      final middle = Offset.lerp(home, settings, .56)!;
      await gesture.moveTo(middle);
      await gesture.moveTo(
        middle + Offset((settings.dx - home.dx).sign * 6, 0),
      );
      await tester.pump();
      expect(tester.getCenter(indicator).dx, closeTo(middle.dx, 9));
      expect(tester.widget<NavigationBar>(dock).selectedIndex, 0);
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(tester.getCenter(indicator).dx, closeTo(home.dx, 1));

      final second = await tester.startGesture(home);
      await second.moveTo(middle);
      await second.moveTo(settings);
      await tester.pump();
      await second.up();
      await tester.pumpAndSettle();
      expect(tester.widget<NavigationBar>(dock).selectedIndex, 2);
      expect(tester.getCenter(indicator).dx, closeTo(settings.dx, 1));
    });
  }

  testWidgets('dock glass travels between tabs after a tap', (tester) async {
    await _mountShell(tester);
    final indicator = find.byKey(const ValueKey('navigation-glass-lens'));
    final raised = find.byKey(const ValueKey('navigation-glass-raised'));
    final rail = find.byKey(const ValueKey('navigation-dock-backdrop'));
    expect(raised, findsNothing);
    final start = tester.getCenter(indicator).dx;
    await tester.tap(find.text('Settings').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 85));
    expect(raised, findsOneWidget);
    expect(
      tester.getSize(indicator).height,
      lessThan(tester.getRect(rail).height),
    );
    final during = tester.getCenter(indicator).dx;
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 90));
    expect(raised, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 110));
    expect(raised, findsNothing);
    final end = tester.getCenter(indicator).dx;
    expect(during, inExclusiveRange(start, end));
  });

  testWidgets(
    'dock lens lifts from its own position and ignores outside drag',
    (tester) async {
      await _mountShell(tester);
      final lens = find.byKey(const ValueKey('navigation-glass-lens'));
      final raised = find.byKey(const ValueKey('navigation-glass-raised'));
      final nav = find.byType(NavigationBar);
      final tabs = find.descendant(
        of: nav,
        matching: find.byType(NavigationDestination),
      );
      final center = tester.getCenter(lens);
      expect(raised, findsNothing);
      final outside = await tester.startGesture(tester.getCenter(tabs.at(1)));
      await outside.moveTo(tester.getCenter(tabs.at(2)));
      await tester.pumpAndSettle();
      expect(tester.getCenter(lens), center);
      expect(raised, findsNothing);
      await outside.up();
      await tester.pumpAndSettle();
      expect(tester.widget<NavigationBar>(nav).selectedIndex, 0);

      final touching = await tester.startGesture(center + const Offset(26, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 130));
      expect(raised, findsOneWidget);
      expect(tester.getCenter(lens).dx, closeTo(center.dx, 1));
      final heldBounds = tester.getRect(lens);
      final rail = find.byKey(const ValueKey('navigation-dock-backdrop'));
      final railBounds = tester.getRect(rail);
      final heldLight = tester
          .widget<GlassSurface>(raised)
          .opticalSettings!
          .rimLight;
      await touching.moveBy(const Offset(90, 0));
      await tester.pump();
      final draggedBounds = tester.getRect(lens).shift(const Offset(-90, 0));
      expect(draggedBounds.width, lessThan(heldBounds.width));
      expect(draggedBounds.height, greaterThan(heldBounds.height));
      expect(draggedBounds.height, greaterThan(tester.getRect(rail).height));
      expect(draggedBounds.center.dx, greaterThan(heldBounds.center.dx));
      expect(tester.getRect(rail).size, railBounds.size);
      expect(
        tester.widget<GlassSurface>(raised).opticalSettings!.rimLight,
        greaterThan(heldLight),
      );
      final nextTab = tester.getCenter(tabs.at(1));
      final nextIcon = find.byKey(
        const ValueKey('navigation-dock-destination-1'),
      );
      for (final offset in [-30.0, 0.0, 30.0]) {
        await touching.moveTo(Offset(nextTab.dx + 26 + offset, center.dy));
        await tester.pump();
        expect(tester.getRect(lens).contains(nextTab), isTrue);
        final scale = tester.widget<Transform>(nextIcon).transform.entry(0, 0);
        expect(scale, closeTo(.83, .001));
      }
      final beforePull = tester.getRect(rail);
      await touching.moveTo(Offset(beforePull.right + 75, center.dy));
      await tester.pump();
      expect(tester.getRect(rail).width, greaterThan(beforePull.width));
      expect(tester.getRect(rail).center.dx, greaterThan(beforePull.center.dx));
      await touching.cancel();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      expect(raised, findsOneWidget);
      expect(
        tester.widget<GlassSurface>(raised).visibility,
        inExclusiveRange(0, 1),
      );
      await tester.pump(const Duration(milliseconds: 70));
      expect(raised, findsNothing);
      await tester.pumpAndSettle();
      expect(raised, findsNothing);
      expect(tester.getCenter(lens), center);
    },
  );

  testWidgets('bottom destination has a gentle elastic pressed state', (
    tester,
  ) async {
    await _mountShell(tester, performanceMode: true);
    expect(find.byType(ClayNavigationIcon), findsNWidgets(3));
    expect(find.byKey(const ValueKey('navigation-glass-lens')), findsNothing);
    final destination = find.byType(NavigationDestination).first;
    final scaleFinder = find.ancestor(
      of: destination,
      matching: find.byType(AnimatedScale),
    );
    final gesture = await tester.startGesture(tester.getCenter(destination));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widget<AnimatedScale>(scaleFinder).scale, .94);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedScale>(scaleFinder).scale, 1);
  });

  testWidgets('navigation feedback sends short haptic and dedicated pop', (
    tester,
  ) async {
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          calls.add(call.arguments as String);
        }
        return null;
      },
    );
    const channel = MethodChannel('dev.nirang.client/feedback');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });
    await InteractionFeedback.playNavigation('haptic');
    expect(
      calls,
      containsAll(['HapticFeedbackType.selectionClick', 'playNavigation']),
    );
    calls.clear();
    await InteractionFeedback.playNavigation('sound');
    expect(
      calls,
      containsAll(['HapticFeedbackType.selectionClick', 'playNavigation']),
    );
    calls.clear();
    await InteractionFeedback.playNavigation('off');
    expect(calls, isEmpty);
  });
}
