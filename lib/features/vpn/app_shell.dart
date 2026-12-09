import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as glass;

import '../../core/diagnostics.dart';
import '../../core/interaction_feedback.dart';
import '../../core/localization/app_strings.dart';
import '../../core/platform/native_models.dart';
import '../../core/theme/app_theme.dart';
import '../../core/update_checker.dart';
import '../../core/registration/device_registration.dart';
import '../../core/user_facing_error.dart';
import '../../core/widgets/glass_dialog.dart';
import '../../core/widgets/glass_surface.dart';
import '../../core/widgets/clay_surface.dart';
import '../../core/widgets/menu_activity.dart';
import '../../core/widgets/update_dialog.dart';
import '../../core/widgets/telegram_mark.dart';
import '../../core/widgets/startup_loading.dart';
import '../../core/widgets/whats_new_dialog.dart';
import '../servers/servers_screen.dart';
import '../settings/settings_screen.dart';
import 'app_controller.dart';
import 'home_screen.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final _chromeBackdropKey = BackdropKey();
  int _index = 0;
  final _pageController = PageController();
  bool _tabAnimating = false;
  int _tabAnimationGeneration = 0;
  bool _reminderQueued = false;
  bool _performancePromptQueued = false;
  bool _startupUpdateCheckQueued = false;
  bool _startupUpdateCheckFinished = false;
  ReleaseCheckResult? _pendingStartupUpdate;
  bool _whatsNewQueued = false;
  bool _whatsNewFinished = false;
  BilingualReleaseNotes? _claimedStartupNotes;
  bool _autoConnectQueued = false;

  @override
  void initState() {
    super.initState();
    NirangDiagnostics.currentFeature = 'home';
    deviceAccessVerified.addListener(_onAccessVerified);
    startupNetworkReady.addListener(_onNetworkReady);
    MenuActivity.isOpen.addListener(_onMenuChanged);
    // Preparation may have completed behind the access screen, before these
    // listeners existed. Process that current state once as well as updates.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(appControllerProvider).whenData(_handleStartupState);
      }
    });
  }

  @override
  void dispose() {
    deviceAccessVerified.removeListener(_onAccessVerified);
    startupNetworkReady.removeListener(_onNetworkReady);
    MenuActivity.isOpen.removeListener(_onMenuChanged);
    _pageController.dispose();
    super.dispose();
  }

  void _pageChanged(int value) {
    if (_tabAnimating || value == _index) return;
    _activatePage(value);
  }

  bool _isPageVisible(int index) {
    if (!_pageController.hasClients) return index == _index;
    final page = _pageController.page;
    // PageView uses full-width pages. Keep BOTH partially visible pages live,
    // including the intermediate page when Home -> Settings skips a tab.
    // Read current scroll metrics, not _index (which changes before animation).
    return page == null ? index == _index : (page - index).abs() < 1;
  }

  void _activatePage(int value) {
    NirangDiagnostics.currentFeature = const [
      'home',
      'servers',
      'settings',
    ][value];
    setState(() => _index = value);
    final mode =
        ref.read(appControllerProvider).asData?.value.settings.feedbackMode ??
        'off';
    unawaited(InteractionFeedback.playNavigation(mode));
  }

  Future<void> _selectPage(int value) async {
    if (MenuActivity.isOpen.value ||
        (value == _index &&
            _pageController.hasClients &&
            ((_pageController.page ?? value.toDouble()) - value).abs() <
                .001) ||
        !_pageController.hasClients) {
      return;
    }
    _activatePage(value);
    if (MediaQuery.disableAnimationsOf(context)) {
      _pageController.jumpToPage(value);
      return;
    }
    _tabAnimating = true;
    // An interrupted DrivenScrollActivity also reports shouldIgnorePointer
    // true; Flutter doesn't reset our early unlock when true stays true.
    _pageController.position.context.setIgnorePointer(true);
    final generation = ++_tabAnimationGeneration;
    try {
      await _pageController.animateToPage(
        value,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    } finally {
      if (mounted && generation == _tabAnimationGeneration) {
        _tabAnimating = false;
        if (_pageController.hasClients) {
          // Layout/startup changes or a gesture can interrupt a driven scroll.
          // Its completion does not prove the requested page was reached.
          final actual = _pageController.page?.round();
          if (actual != null && actual != _index) _activatePage(actual);
          _pageController.position.context.setIgnorePointer(false);
        }
        ref.read(appControllerProvider).whenData(_handleStartupState);
      }
    }
  }

  void _onAccessVerified() => _tryAutoConnect();

  void _onMenuChanged() {
    if (!mounted || MenuActivity.isOpen.value) return;
    _queueStartupWork(
      () => ref.read(appControllerProvider).whenData(_handleStartupState),
    );
  }

  void _onNetworkReady() {
    if (startupNetworkReady.value) {
      ref.read(appControllerProvider).whenData(_handleStartupState);
    }
  }

  bool _onPagerScroll(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.horizontal) {
      return false;
    }
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails == null) {
      _unlockDestination();
    }
    return false;
  }

  void _unlockDestination() {
    if (!_pageController.hasClients || MenuActivity.isOpen.value) return;
    final page = _pageController.page;
    if (page == null || (page - _index).abs() > .2) return;
    // ScrollContext is Flutter's public pointer-policy interface. Let the
    // destination accept touches once 80% is visible, without stopping the
    // animation or reaching into ScrollableState's protected implementation.
    _pageController.position.context.setIgnorePointer(false);
  }

  void _queueStartupWork(VoidCallback work) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) work();
    });
    // A preloaded, idle shell otherwise has no next frame to run this callback.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _handleStartupState(AppSnapshot app) {
    if (!app.settings.performanceModePrompted) {
      if (!_performancePromptQueued) {
        _performancePromptQueued = true;
        _queueStartupWork(_showPerformanceModePrompt);
      }
      return;
    }
    if (deviceAccessVerified.value > 0) _tryAutoConnect();
    if (!startupNetworkReady.value) return;
    if (!_startupUpdateCheckQueued && !app.connection.isBusy) {
      _startupUpdateCheckQueued = true;
      _queueStartupWork(() => _checkForStartupUpdate(app.appVersion));
    }
    if (!_whatsNewFinished &&
        !_whatsNewQueued &&
        !_tabAnimating &&
        !MenuActivity.isOpen.value) {
      _whatsNewQueued = true;
      _queueStartupWork(() => _showWhatsNewIfNeeded(app));
    }
    if (!_whatsNewFinished) return;
    final update = _pendingStartupUpdate;
    if (update != null && !_tabAnimating && !MenuActivity.isOpen.value) {
      _pendingStartupUpdate = null;
      _queueStartupWork(() => _showStartupUpdate(update));
    } else if (_startupUpdateCheckFinished) {
      _queueTelegramReminder(app);
    }
  }

  void _tryAutoConnect() {
    if (!startupNetworkReady.value ||
        _autoConnectQueued ||
        deviceAccessBlock.value != null ||
        deviceUpdateRequired.value) {
      return;
    }
    final app = ref.read(appControllerProvider).asData?.value;
    if (app == null ||
        !app.settings.autoConnect ||
        !app.connection.canConnect ||
        app.selectedServer == null) {
      return;
    }
    _autoConnectQueued = true;
    unawaited(_connectAutomatically());
  }

  Future<void> _connectAutomatically() async {
    try {
      await ref.read(appControllerProvider.notifier).connect();
    } catch (_) {
      // AppController publishes the user-facing failure state and diagnostic log.
    }
  }

  @override
  Widget build(BuildContext context) {
    final shellState = ref.watch(
      appControllerProvider.select(
        (value) => (
          ready: value.asData != null,
          loading: value.isLoading,
          error: value.hasError
              ? userFacingError(value.error!, persian: false).combined
              : null,
          performanceMode:
              value.asData?.value.settings.performanceMode ?? false,
        ),
      ),
    );
    ref.listen(appControllerProvider, (_, next) {
      next.whenData(_handleStartupState);
    });

    if (!shellState.ready && shellState.loading) {
      return const StartupLoadingScreen(stage: StartupStage.settings);
    }
    if (!shellState.ready) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline_rounded, size: 42),
                const SizedBox(height: 12),
                Text(
                  '${context.s('operationFailed')}\n${shellState.error ?? context.s('unknown')}',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => ref.invalidate(appControllerProvider),
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(context.s('refresh')),
                ),
              ],
            ),
          ),
        ),
      );
    }

    const pages = [HomeScreen(), ServersScreen(), SettingsScreen()];
    final viewport = MediaQuery.of(context);
    // Only these two non-overlapping sigma-8 panels share a pristine input.
    // Keep at least 3*sigma on each side; compact/keyboard layouts use their
    // independent inputs. Never share this key with optical headers/popups.
    final chromeGap =
        viewport.size.height -
        viewport.viewInsets.bottom -
        viewport.padding.vertical -
        kToolbarHeight -
        72 -
        14;
    final chromeKey = chromeGap > 48 ? _chromeBackdropKey : null;
    final theme = Theme.of(context);
    final legacyDock = shellState.performanceMode;
    Widget destination(
      int index,
      IconData outline,
      IconData filled,
      String label,
    ) {
      final tab = NavigationDestination(
        icon: legacyDock ? ClayNavigationIcon(outline) : _DockIcon(outline),
        selectedIcon: legacyDock
            ? ClayNavigationIcon(filled, selected: true)
            : _DockIcon(filled, selected: true),
        label: label,
      );
      return legacyDock
          ? _ElasticDestination(child: tab)
          : _DockDestination(index: index, child: tab);
    }

    final navigationBar = NavigationBar(
      key: const ValueKey('navigation-tab-controls'),
      height: 72,
      indicatorColor: Colors.transparent,
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      backgroundColor: Colors.transparent,
      elevation: 0,
      selectedIndex: _index,
      onDestinationSelected: _selectPage,
      destinations: [
        destination(
          0,
          Icons.home_outlined,
          Icons.home_rounded,
          context.s('home'),
        ),
        destination(
          1,
          Icons.dns_outlined,
          Icons.dns_rounded,
          context.s('servers'),
        ),
        destination(
          2,
          Icons.settings_outlined,
          Icons.settings_rounded,
          context.s('settings'),
        ),
      ],
    );
    return Scaffold(
      extendBody: true,
      extendBodyBehindAppBar: true,
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        flexibleSpace: FrostedSurface(
          backdropKey: chromeKey,
          sigma: 8,
          tintAlpha: theme.brightness == Brightness.dark ? .45 : .64,
          child: const SizedBox.expand(),
        ),
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(7),
              child: Image.asset(
                'assets/branding/nirang-mark.png',
                width: 30,
                height: 30,
              ),
            ),
            const SizedBox(width: 10),
            const Text('niraNG'),
          ],
        ),
      ),
      body: DecoratedBox(
        decoration: NirangVisualEffects.shellBackground(
          theme,
          reducedEffects: shellState.performanceMode,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Stack(
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: MenuActivity.isOpen,
                builder: (context, menuOpen, _) =>
                    NotificationListener<ScrollNotification>(
                      onNotification: _onPagerScroll,
                      child: PageView(
                        controller: _pageController,
                        physics: menuOpen
                            ? const NeverScrollableScrollPhysics()
                            : const _TabScrollPhysics(),
                        onPageChanged: _pageChanged,
                        children: [
                          for (var index = 0; index < pages.length; index++)
                            _RetainedPage(
                              key: ValueKey(index),
                              child: glass.GlassMotionSync(
                                motion: _pageController,
                                shouldRefresh: () =>
                                    index != 0 &&
                                    !shellState.performanceMode &&
                                    _isPageVisible(index),
                                child: IgnorePointer(
                                  ignoring: index != _index,
                                  child: pages[index],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
              ),
              const _TransientStatusBanner(),
            ],
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
          child: Align(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: legacyDock
                  ? FrostedSurface(
                      backdropKey: chromeKey,
                      radius: 36,
                      sigma: 8,
                      tintAlpha: theme.brightness == Brightness.dark
                          ? .45
                          : .64,
                      child: navigationBar,
                    )
                  : _SlidingDock(bar: navigationBar, backdropKey: chromeKey),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showPerformanceModePrompt() async {
    if (!mounted) return;
    final enable = await showNirangDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => NirangAlertDialog(
        icon: const Icon(Icons.bolt_rounded),
        title: Text(context.s('performanceMode')),
        content: Text(context.s('performanceModeDialogBody')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.s('keepFullEffects')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.s('enable')),
          ),
        ],
      ),
    );
    if (!mounted || enable == null) return;
    await ref.read(appControllerProvider.notifier).updateSettings({
      'performanceMode': enable,
      'performanceModePrompted': true,
    });
  }

  Future<void> _showTelegramReminder() async {
    if (!mounted) return;
    final current = ref.read(appControllerProvider).asData?.value;
    if (current == null ||
        MenuActivity.isOpen.value ||
        deviceAccessBlock.value != null ||
        deviceUpdateRequired.value ||
        !current.telegramEligible ||
        !current.connection.isConnected ||
        current.connection.isBusy) {
      _reminderQueued = false;
      return;
    }
    final optional = current.telegramStage == 'second';
    if (optional) {
      if (!current.hasCompletedPing || current.isPinging) {
        _reminderQueued = false;
        return;
      }
    }
    final controller = ref.read(appControllerProvider.notifier);
    final decision = await showNirangDialog<String>(
      context: context,
      barrierDismissible: false,
      onShown: optional
          ? () {
              // Only consume the once-only reminder after its first visible frame.
              unawaited(
                controller
                    .recordTelegramDecision('second_shown')
                    .catchError((Object _) {}),
              );
            }
          : null,
      builder: (dialogContext) => NirangAlertDialog(
        icon: const TelegramMark(size: 32),
        title: Text(
          optional ? 'اخبار niraNG در تلگرام' : context.s('joinTelegramTitle'),
        ),
        content: optional
            ? const Directionality(
                textDirection: TextDirection.rtl,
                child: Text(
                  'برای اطلاع از نسخه‌های جدید، اخبار و راهنمای برنامه، حتماً عضو کانال تلگرام شوید.',
                ),
              )
            : Text(context.s('joinTelegramBody')),
        actions: [
          if (optional)
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, 'later'),
              child: const Text('بعداً'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, 'join'),
            child: Text(
              optional ? 'عضویت در تلگرام' : context.s('joinTelegram'),
            ),
          ),
        ],
      ),
    );
    if (!mounted || decision == null) return;
    if (decision == 'join') {
      try {
        await controller.openTelegram();
        if (!optional) await controller.recordTelegramDecision('joined');
      } catch (error) {
        if (!mounted) return;
        _reminderQueued = false;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              userFacingError(
                error,
                persian: Localizations.localeOf(context).languageCode == 'fa',
              ).combined,
            ),
          ),
        );
      }
    }
  }

  Future<void> _checkForStartupUpdate(String currentVersion) async {
    if (!mounted) return;
    try {
      final release = await const GitHubUpdateChecker(
        requestTimeout: Duration(seconds: 7),
      ).check(currentVersion);
      if (mounted && release.updateAvailable) _pendingStartupUpdate = release;
    } catch (_) {
      // Startup checks are intentionally silent when offline or unavailable.
    } finally {
      _startupUpdateCheckFinished = _pendingStartupUpdate == null;
      if (mounted)
        ref.read(appControllerProvider).whenData(_handleStartupState);
    }
  }

  Future<void> _showStartupUpdate(ReleaseCheckResult update) async {
    if (MenuActivity.isOpen.value || _tabAnimating) {
      _pendingStartupUpdate = update;
      return;
    }
    try {
      if (ModalRoute.of(context)?.isCurrent == true &&
          deviceAccessBlock.value == null &&
          !deviceUpdateRequired.value) {
        await showUpdateOptionsDialog(context, update);
      }
    } catch (_) {
      // Optional update prompts must not interrupt the current session.
    } finally {
      _startupUpdateCheckFinished = true;
      if (mounted)
        ref.read(appControllerProvider).whenData(_handleStartupState);
    }
  }

  Future<void> _showWhatsNewIfNeeded(AppSnapshot app) async {
    try {
      var notes = _claimedStartupNotes;
      if (notes == null) {
        if (!shouldShowWhatsNew(
          appBuild: app.appBuild,
          seenBuild: app.whatsNewSeenBuild,
          upgradedFromBuild: app.whatsNewUpgradeFromBuild,
        )) {
          return;
        }
        final version = SemanticVersion.parse(app.appVersion);
        notes = parseBilingualReleaseNotes(
          await rootBundle.loadString('assets/release_notes/$version.md'),
        );
        if (!mounted ||
            notes.forLanguage(app.settings.language).trim().isEmpty) {
          return;
        }
        // Keep the process-wide claim while a user-opened menu defers display.
        final claimed = await ref
            .read(appControllerProvider.notifier)
            .claimWhatsNew();
        if (!mounted || !claimed) return;
        _claimedStartupNotes = notes;
      }
      if (_tabAnimating || MenuActivity.isOpen.value) {
        // Tab completion and menu close retry with the already loaded notes.
        _whatsNewQueued = false;
        return;
      }
      if (ModalRoute.of(context)?.isCurrent != true ||
          deviceAccessBlock.value != null ||
          deviceUpdateRequired.value) {
        return;
      }
      final readyNotes = notes;
      await showNirangDialog<bool>(
        context: context,
        animate: false,
        builder: (_) => WhatsNewDialog.ready(
          persian: Localizations.localeOf(context).languageCode == 'fa',
          notes: readyNotes,
        ),
      );
    } catch (_) {
      // Optional startup notes must never prevent use of the application.
    } finally {
      // A user's open menu defers this notice until the menu-close listener.
      if (_whatsNewQueued) _whatsNewFinished = true;
      if (_whatsNewFinished) {
        _claimedStartupNotes = null;
        if (mounted)
          ref.read(appControllerProvider).whenData(_handleStartupState);
      }
    }
  }

  void _queueTelegramReminder(AppSnapshot app) {
    if (_reminderQueued ||
        MenuActivity.isOpen.value ||
        deviceAccessBlock.value != null ||
        deviceUpdateRequired.value ||
        !app.settings.performanceModePrompted ||
        !app.telegramEligible ||
        !app.connection.isConnected ||
        app.connection.isBusy ||
        app.isPinging ||
        (app.telegramStage == 'second' && !app.hasCompletedPing)) {
      return;
    }
    _reminderQueued = true;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _showTelegramReminder(),
    );
  }
}

/// Horizontal and vertical recognizers compete in Flutter's gesture arena;
/// once a list's vertical drag wins, this pager cannot steal that gesture.
class _TabScrollPhysics extends PageScrollPhysics {
  const _TabScrollPhysics({super.parent});

  @override
  _TabScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _TabScrollPhysics(parent: buildParent(ancestor));

  // A critically damped page spring settles without the long overdamped
  // list-scroll tail. Keep drag position/velocity continuous; never jump to
  // the destination to conceal the final pixels.
  static final _pageSpring = SpringDescription.withDampingRatio(
    mass: .5,
    stiffness: 300,
    ratio: 1,
  );

  @override
  SpringDescription get spring => _pageSpring;

  @override
  double get minFlingVelocity => 650;

  @override
  double get minFlingDistance => 32;

  @override
  double get dragStartDistanceMotionThreshold => 18;
}

class _RetainedPage extends StatefulWidget {
  const _RetainedPage({required this.child, super.key});
  final Widget child;
  @override
  State<_RetainedPage> createState() => _RetainedPageState();
}

class _RetainedPageState extends State<_RetainedPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class _SlidingDock extends StatefulWidget {
  const _SlidingDock({required this.bar, required this.backdropKey});

  final NavigationBar bar;
  final BackdropKey? backdropKey;

  @override
  State<_SlidingDock> createState() => _SlidingDockState();
}

class _SlidingDockState extends State<_SlidingDock> {
  static const _slideDuration = Duration(milliseconds: 220);
  static const _tapLiftDuration = Duration(milliseconds: 146);
  final _lens = GlobalKey();
  final _lensTouch = ValueNotifier<Offset?>(null);
  Timer? _slideEnd;
  int? _pointer;
  double _grabOffset = 0;
  double? _heldCenter;
  double? _dragX;
  double _releasedDragDistance = 0;
  int? _dragDestination;
  int _tapSlots = 1;

  @override
  void didUpdateWidget(covariant _SlidingDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bar.selectedIndex == widget.bar.selectedIndex) return;
    _slideEnd?.cancel();
    _tapSlots = (oldWidget.bar.selectedIndex - widget.bar.selectedIndex).abs();
    final cameFromDrag = _dragDestination == widget.bar.selectedIndex;
    _dragDestination = null;
    if (!cameFromDrag && _pointer == null) _releasedDragDistance = 0;
    _slideEnd = cameFromDrag
        ? null
        : Timer(_tapLiftDuration, () => setState(() => _slideEnd = null));
  }

  @override
  void dispose() {
    _slideEnd?.cancel();
    _lensTouch.dispose();
    super.dispose();
  }

  void _grab(PointerDownEvent event) {
    if (_pointer != null || event.buttons != kPrimaryButton) return;
    final box = _lens.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final point = box.globalToLocal(event.position);
    if (!(Offset.zero & box.size).contains(point)) return;
    _grabOffset = point.dx - box.size.width / 2;
    _lensTouch.value = event.localPosition;
    setState(() {
      _pointer = event.pointer;
      _heldCenter = event.localPosition.dx - _grabOffset;
      _releasedDragDistance = 0;
    });
  }

  void _release() {
    if (_pointer == null) return;
    _lensTouch.value = null;
    final heldCenter = _heldCenter ?? 0;
    setState(() {
      _releasedDragDistance = (_dragX ?? heldCenter) - heldCenter;
      _pointer = null;
      _heldCenter = null;
      _dragX = null;
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final bar = widget.bar;
      final count = bar.destinations.length;
      final width = constraints.maxWidth;
      final slot = width / count;
      final rtl = Directionality.of(context) == TextDirection.rtl;
      final selected = rtl ? count - 1 - bar.selectedIndex : bar.selectedIndex;
      final minCenter = slot / 2;
      final maxCenter = width - minCenter;
      final drag = _dragX;
      final position = drag ?? _heldCenter ?? (selected + .5) * slot;
      final center = position.clamp(minCenter, maxCenter);
      final reducedMotion = MediaQuery.disableAnimationsOf(context);
      final dark = Theme.of(context).brightness == Brightness.dark;
      final contrast = MediaQuery.highContrastOf(context);
      final pixel = 1 / MediaQuery.devicePixelRatioOf(context);
      final held = _pointer != null;
      final lifted = held || (_slideEnd != null && !reducedMotion);
      final dragDistance = drag == null
          ? _releasedDragDistance
          : drag - (_heldCenter ?? drag);
      final stretch = reducedMotion
          ? 0.0
          : (dragDistance / (slot * .7)).clamp(-1.0, 1.0);
      return TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: lifted ? 1 : 0),
        duration: reducedMotion
            ? Duration.zero
            : Duration(milliseconds: lifted ? 62 : 104),
        curve: Curves.easeOutCubic,
        builder: (context, lift, _) {
          return TweenAnimationBuilder<double>(
            tween: Tween(begin: center, end: center),
            duration: held || reducedMotion ? Duration.zero : _slideDuration,
            curve: Curves.easeOutCubic,
            builder: (context, center, _) {
              final travel =
                  ((center - (selected + .5) * slot).abs() / (slot * _tapSlots))
                      .clamp(0.0, 1.0);
              final motion = reducedMotion
                  ? 0.0
                  : math.max(
                      stretch.abs(),
                      held ? 0.0 : math.sin(math.pi * travel),
                    );
              // A tap squeezes the free-moving lens in flight. A held lens
              // stays full-height and keeps the drag's horizontal response.
              final tapSqueeze = !held && _releasedDragDistance == 0
                  ? motion
                  : 0.0;
              final lensWidth =
                  slot *
                  (.85 + (.085 - .05 * motion - .13 * tapSqueeze) * lift);
              final lensCenter = center + 2.5 * stretch * lift;
              final lensInset =
                  8 * (1 - lift) + (14 * tapSqueeze - 2.5 - motion) * lift;
              final lensRadius =
                  math.min(lensWidth, (bar.height ?? 72) - 2 * lensInset) / 2;
              final edgePull = reducedMotion
                  ? 0.0
                  : ((position - center) / slot).clamp(-.65, .65) * lift;
              final railScaleX = 1 + .021 * lift + .072 * edgePull.abs();
              final railScaleY = 1 + .027 * lift;
              final railShift = edgePull * 10;
              final railClip = _DockRailClip(
                center:
                    width / 2 +
                    (lensCenter - width / 2 - railShift) / railScaleX,
                halfWidth: lensWidth * .41 / railScaleX,
                depth: 1.65 * lift,
              );
              final lens = Positioned(
                key: const ValueKey('navigation-lens-position'),
                left: lensCenter - lensWidth / 2,
                width: lensWidth,
                top: lensInset,
                bottom: lensInset,
                child: IgnorePointer(
                  key: _lens,
                  child: _DockLens(
                    lift: lift,
                    stretch: stretch,
                    radius: lensRadius,
                    motion: motion,
                    touch: _lensTouch,
                    origin: Offset(lensCenter - lensWidth / 2, lensInset),
                  ),
                ),
              );
              return Listener(
                onPointerDown: _grab,
                onPointerMove: (event) {
                  if (event.pointer == _pointer) {
                    _lensTouch.value = event.localPosition;
                  }
                },
                onPointerUp: (event) {
                  if (event.pointer == _pointer && _dragX == null) _release();
                },
                // An accepted drag can report an end on pointer cancellation.
                onPointerCancel: (event) {
                  if (event.pointer == _pointer) _release();
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  dragStartBehavior: DragStartBehavior.down,
                  onHorizontalDragUpdate: (details) {
                    if (_pointer != null) {
                      setState(
                        () => _dragX = details.localPosition.dx - _grabOffset,
                      );
                    }
                  },
                  onHorizontalDragEnd: (_) {
                    final position = _dragX;
                    _release();
                    if (position == null) return;
                    final visual = (position / slot).floor().clamp(
                      0,
                      count - 1,
                    );
                    final destination = rtl ? count - 1 - visual : visual;
                    if (destination != bar.selectedIndex)
                      _dragDestination = destination;
                    bar.onDestinationSelected?.call(destination);
                  },
                  child: Stack(
                    key: const ValueKey('navigation-glass-dock'),
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        child: Transform(
                          transform: Matrix4.identity()
                            ..translateByDouble(railShift, 0, 0, 1)
                            ..scaleByDouble(railScaleX, railScaleY, 1, 1),
                          alignment: Alignment.center,
                          transformHitTests: false,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(36),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: dark ? .20 : .10,
                                  ),
                                  offset: const Offset(0, 5),
                                  blurRadius: 16,
                                ),
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: dark ? .25 : .08,
                                  ),
                                  offset: const Offset(0, 1),
                                  blurRadius: 3,
                                ),
                              ],
                            ),
                            child: CustomPaint(
                              foregroundPainter: _DockRim(
                                dark: dark,
                                pixel: pixel,
                                strength: contrast ? 0 : .58 * (1 - lift),
                                radius: 36,
                              ),
                              child: ClipPath(
                                key: const ValueKey(
                                  'navigation-dock-rail-clip',
                                ),
                                clipper: railClip,
                                clipBehavior: lift > .001
                                    ? Clip.antiAlias
                                    : Clip.none,
                                child: FrostedSurface(
                                  key: const ValueKey(
                                    'navigation-dock-backdrop',
                                  ),
                                  backdropKey: widget.backdropKey,
                                  radius: 36,
                                  sigma: 8,
                                  tintAlpha: (dark ? .32 : .38) + .075 * lift,
                                  child: const SizedBox.expand(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Leave the opaque high-contrast fallback below the tabs.
                      if (lift <= .001 || contrast) lens,
                      KeyedSubtree(
                        child: _DockOptics(
                          scales: [
                            for (var index = 0; index < count; index++)
                              _dockTabScale(
                                tabX:
                                    ((rtl ? count - 1 - index : index) + .5) *
                                    slot,
                                lensCenter: lensCenter,
                                lensWidth: lensWidth,
                                slot: slot,
                                lift: lift,
                              ),
                          ],
                          child: bar,
                        ),
                        key: const ValueKey('navigation-dock-controls'),
                      ),
                      // Sample the real tab row through the raised lens. The
                      // tabs are still painted once and own all input.
                      if (lift > .001 && !contrast) lens,
                    ],
                  ),
                ),
              );
            },
          );
        },
      );
    },
  );
}

// The rail tucks in under the lens on both sides. A level middle and broad
// shoulders keep the edge almost straight while the capsule passes over it.
class _DockRailClip extends CustomClipper<Path> {
  const _DockRailClip({
    required this.center,
    required this.halfWidth,
    required this.depth,
  });

  final double center, halfWidth, depth;

  @override
  Path getClip(Size size) {
    final left = center - halfWidth;
    final right = center + halfWidth;
    final innerLeft = center - halfWidth * .4;
    final innerRight = center + halfWidth * .4;
    final handle = halfWidth * .24;
    final bottom = size.height;
    return Path()
      ..moveTo(0, 0)
      ..lineTo(left, 0)
      ..cubicTo(left + handle, 0, innerLeft - handle, depth, innerLeft, depth)
      ..lineTo(innerRight, depth)
      ..cubicTo(innerRight + handle, depth, right - handle, 0, right, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, bottom)
      ..lineTo(right, bottom)
      ..cubicTo(
        right - handle,
        bottom,
        innerRight + handle,
        bottom - depth,
        innerRight,
        bottom - depth,
      )
      ..lineTo(innerLeft, bottom - depth)
      ..cubicTo(
        innerLeft - handle,
        bottom - depth,
        left + handle,
        bottom,
        left,
        bottom,
      )
      ..lineTo(0, bottom)
      ..close();
  }

  @override
  bool shouldReclip(_DockRailClip oldClipper) =>
      center != oldClipper.center ||
      halfWidth != oldClipper.halfWidth ||
      depth != oldClipper.depth;
}

double _dockTabScale({
  required double tabX,
  required double lensCenter,
  required double lensWidth,
  required double slot,
  required double lift,
}) {
  // Reach full compression as the tab centre crosses the lens edge. Keep
  // that scale across the whole face and release it as the glass moves away.
  final covered =
      ((lensWidth / 2 + slot * .24 - (tabX - lensCenter).abs()) / (slot * .24))
          .clamp(0.0, 1.0);
  return 1 - .17 * lift * (covered * covered * (3 - 2 * covered));
}

class _DockOptics extends InheritedWidget {
  const _DockOptics({required this.scales, required super.child});

  final List<double> scales;

  @override
  bool updateShouldNotify(_DockOptics oldWidget) =>
      !listEquals(scales, oldWidget.scales);
}

class _DockDestination extends StatelessWidget {
  const _DockDestination({required this.index, required this.child});

  final int index;
  final NavigationDestination child;

  @override
  Widget build(BuildContext context) => Transform.scale(
    key: ValueKey('navigation-dock-destination-$index'),
    scale:
        context
            .dependOnInheritedWidgetOfExactType<_DockOptics>()
            ?.scales[index] ??
        1,
    transformHitTests: false,
    child: child,
  );
}

class _DockLens extends StatelessWidget {
  const _DockLens({
    required this.lift,
    required this.stretch,
    required this.radius,
    required this.motion,
    required this.touch,
    required this.origin,
  });

  final double lift;
  final double stretch;
  final double radius;
  final double motion;
  final ValueListenable<Offset?> touch;
  final Offset origin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final contrast = MediaQuery.highContrastOf(context);
    final lifted = lift > .001;
    final side = contrast
        ? BorderSide(color: scheme.onSurface.withValues(alpha: .8))
        : BorderSide.none;
    final surface = DecoratedBox(
      key: const ValueKey('navigation-glass-lens'),
      decoration: ShapeDecoration(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(lifted ? radius : 32),
          side: side,
        ),
        color: scheme.primary.withValues(
          alpha: (dark ? .18 : .12) * (1 - lift),
        ),
        shadows: lifted
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: dark ? .18 : .08),
                  offset: const Offset(0, 1),
                  blurRadius: 2,
                  spreadRadius: -1,
                ),
              ],
      ),
      child: lifted && !contrast
          ? CustomPaint(
              painter: _DockLensLight(
                lift: lift,
                radius: radius,
                dark: dark,
                touch: touch,
                origin: origin,
              ),
              child: const SizedBox.expand(),
            )
          : const SizedBox.expand(),
    );
    final bezel = CustomPaint(
      foregroundPainter: _DockRim(
        dark: dark,
        pixel: 1 / MediaQuery.devicePixelRatioOf(context),
        strength: contrast ? 0 : .42,
        radius: 32,
      ),
      child: surface,
    );
    if (!lifted) return bezel;
    return GlassSurface(
      key: const ValueKey('navigation-glass-raised'),
      shape: glass.LiquidRoundedRectangle(borderRadius: radius),
      visibility: lift,
      backdropBlur: 0,
      clipExpansion: const EdgeInsets.all(6),
      fallbackTintAlpha: dark ? .05 : .04,
      opticalSettings:
          GlassSurface.settingsFor(theme.brightness, backdropBlur: 0)
              .copyWith(
                lensModel: glass.GlassLensModel.spherical,
                thickness: 29,
                refractiveIndex: dark ? 1.32 : 1.23,
                chromaticAberration: dark ? .10 : .065,
                saturation: 1,
                lightAngle: math.acos(stretch),
                lightIntensity: 0,
                fresnelStrength: 0,
                ambientRim: 0,
                rimLight: .88 + .18 * stretch.abs(),
                rimShade: dark ? .025 : .035,
                // For the dock this slot drives the colour spread during motion.
                rimShadeEnds: motion,
                edgeAbsorption: .025,
                whitenStrength: 0,
                whitenGated: false,
                shadow: [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: (dark ? .48 : .13) * lift,
                    ),
                    offset: const Offset(0, 3),
                    blurRadius: 10,
                  ),
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: (dark ? .33 : .045) * lift,
                    ),
                    offset: const Offset(0, 2),
                    blurRadius: 4,
                  ),
                ],
              )
              .withDockOptics(lift),
      child: surface,
    );
  }
}

class _DockLensLight extends CustomPainter {
  _DockLensLight({
    required this.lift,
    required this.radius,
    required this.dark,
    required this.touch,
    required this.origin,
  }) : super(repaint: touch);

  final double lift, radius;
  final bool dark;
  final ValueListenable<Offset?> touch;
  final Offset origin;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final capsule = RRect.fromRectAndRadius(bounds, Radius.circular(radius));
    final point = touch.value;
    if (point != null) {
      final local = point - origin;
      final falloff = size.height * .56;
      canvas.save();
      canvas.clipRRect(capsule);
      canvas.drawCircle(
        local,
        falloff,
        Paint()
          ..shader = ui.Gradient.radial(
            local,
            falloff,
            [
              Colors.white.withValues(alpha: (dark ? .13 : .21) * lift),
              Colors.white.withValues(alpha: (dark ? .045 : .095) * lift),
              Colors.transparent,
            ],
            const [0, .45, 1],
          ),
      );
      canvas.restore();
    }

    // Bright surfaces already show the shader rim. Adding a separate
    // painted glint there makes a second contour as the lens moves.
    if (!dark) return;
    final rim = Path()..addRRect(capsule.deflate(.65));
    final metric = rim.computeMetrics().firstOrNull;
    if (metric == null) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8
      ..strokeCap = StrokeCap.round;
    void glint(double start, double end, double strength) {
      final from = metric.length * start;
      final to = metric.length * end;
      final first = metric.getTangentForOffset(from)!.position;
      final last = metric.getTangentForOffset(to)!.position;
      paint.shader = ui.Gradient.linear(
        first,
        last,
        [
          Colors.transparent,
          Colors.white.withValues(alpha: strength * lift),
          Colors.transparent,
        ],
        const [0, .46, 1],
      );
      canvas.drawPath(metric.extractPath(from, to), paint);
    }

    glint(.035, .19, .27);
    glint(.54, .67, .16);
  }

  @override
  bool shouldRepaint(_DockLensLight oldDelegate) =>
      oldDelegate.lift != lift ||
      oldDelegate.radius != radius ||
      oldDelegate.dark != dark ||
      oldDelegate.touch != touch ||
      oldDelegate.origin != origin;
}

// Stroke the real shape so the silhouette reads over pale or busy content.
// The optical shader still owns the transmitted image and side reflections.
class _DockRim extends CustomPainter {
  const _DockRim({
    required this.dark,
    required this.pixel,
    required this.strength,
    required this.radius,
  });

  final bool dark;
  final double pixel, strength, radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (strength == 0) return;
    final bounds = Offset.zero & size;
    final rim = RRect.fromRectAndRadius(bounds, Radius.circular(radius));
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = pixel;
    canvas.drawRRect(
      rim.deflate(pixel / 2),
      stroke
        ..color = Colors.black.withValues(alpha: (dark ? .40 : .13) * strength),
    );
    final light = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Colors.white.withValues(alpha: (dark ? .44 : .84) * strength),
        Colors.white.withValues(alpha: .42 * strength),
        Colors.white.withValues(alpha: 0),
        Colors.black.withValues(alpha: (dark ? .40 : .19) * strength),
        Colors.white.withValues(alpha: .35 * strength),
      ],
      stops: const [0, .34, .57, .81, 1],
    );
    canvas.drawRRect(
      rim.deflate(pixel * 1.5),
      stroke..shader = light.createShader(bounds),
    );
  }

  @override
  bool shouldRepaint(_DockRim oldDelegate) =>
      oldDelegate.dark != dark ||
      oldDelegate.pixel != pixel ||
      oldDelegate.strength != strength ||
      oldDelegate.radius != radius;
}

class _DockIcon extends StatelessWidget {
  const _DockIcon(this.icon, {this.selected = false});

  final IconData icon;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: 46,
      height: 38,
      child: Icon(
        icon,
        size: 28,
        color: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
      ),
    );
  }
}

class _ElasticDestination extends StatefulWidget {
  const _ElasticDestination({required this.child});
  final Widget child;
  @override
  State<_ElasticDestination> createState() => _ElasticDestinationState();
}

class _ElasticDestinationState extends State<_ElasticDestination> {
  bool _pressed = false;
  Offset _origin = Offset.zero;
  Offset _drag = Offset.zero;
  void _stretch(Offset value) {
    setState(
      () => _drag = Offset(
        value.dx.clamp(-10.0, 10.0),
        value.dy.clamp(-8.0, 8.0),
      ),
    );
  }

  void _release() {
    setState(() {
      _pressed = false;
      _drag = Offset.zero;
    });
  }

  void _press(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (event) {
      _origin = event.position;
      _press(true);
    },
    onPointerUp: (_) => _release(),
    onPointerCancel: (_) => _release(),
    child: GestureDetector(
      // Winning a drag cancels NavigationDestination's tap recognizer.
      onPanStart: (details) => _stretch(details.globalPosition - _origin),
      onPanUpdate: (details) => _stretch(_drag + details.delta),
      onPanEnd: (_) => _release(),
      onPanCancel: _release,
      child: AnimatedContainer(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : Duration(milliseconds: _pressed ? 65 : 240),
        curve: _pressed ? Curves.easeOutCubic : Curves.elasticOut,
        transformAlignment: Alignment.center,
        transform: Matrix4.identity()
          ..translateByDouble(_drag.dx * .45, _drag.dy * .45, 0, 1)
          ..scaleByDouble(
            1 + _drag.dx.abs() * .004,
            1 + _drag.dy.abs() * .004,
            1,
            1,
          ),
        child: AnimatedScale(
          scale: _pressed ? .94 : 1,
          duration:
              (MediaQuery.disableAnimationsOf(context) ||
                  MediaQuery.highContrastOf(context))
              ? Duration.zero
              : Duration(milliseconds: _pressed ? 90 : 260),
          curve: _pressed ? Curves.easeOutCubic : Curves.elasticOut,
          child: ClayPress(pressed: _pressed, child: widget.child),
        ),
      ),
    ),
  );
}

bool shouldShowWhatsNew({
  required int appBuild,
  required int seenBuild,
  required int upgradedFromBuild,
}) =>
    appBuild > 0 &&
    upgradedFromBuild >= 0 &&
    upgradedFromBuild < appBuild &&
    seenBuild < appBuild;

class _TransientStatusBanner extends ConsumerWidget {
  const _TransientStatusBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(
      appControllerProvider.select((value) => value.asData?.value.notice),
    );
    final scheme = Theme.of(context).colorScheme;
    final semantic = context.semanticColors;
    final color = switch (notice?.tone) {
      NoticeTone.success => semantic.success,
      NoticeTone.error => scheme.error,
      _ => scheme.primary,
    };
    return PositionedDirectional(
      start: 16,
      end: 16,
      bottom: MediaQuery.paddingOf(context).bottom + 12,
      child: IgnorePointer(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 180),
          child: notice == null
              ? const SizedBox.shrink()
              : ClaySurface(
                  key: ValueKey(notice.id),
                  color: Color.alphaBlend(
                    color.withValues(alpha: .14),
                    scheme.surfaceContainerHigh,
                  ),
                  radius: 18,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (notice.tone == NoticeTone.processing)
                          SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: color,
                            ),
                          )
                        else
                          Icon(
                            notice.tone == NoticeTone.success
                                ? Icons.check_circle_rounded
                                : Icons.error_rounded,
                            size: 18,
                            color: color,
                          ),
                        const SizedBox(width: 9),
                        Flexible(child: Text(notice.message)),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}
