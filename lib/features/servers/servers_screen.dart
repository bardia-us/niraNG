import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as glass;

import '../../core/localization/app_strings.dart';
import '../../core/platform/native_models.dart';
import '../../core/platform/nirang_native.dart';
import '../../core/theme/app_theme.dart';
import '../../core/user_facing_error.dart';
import '../../core/widgets/country_flag_badge.dart';
import '../../core/widgets/psiphon_brand_icon.dart';
import '../../core/widgets/clay_surface.dart';
import '../../core/widgets/server_name_text.dart';
import '../../core/widgets/glass_surface.dart';
import '../../core/widgets/glass_dialog.dart';
import '../../core/widgets/liquid_controls.dart';
import '../../core/widgets/optical_backdrop.dart';
import '../../core/widgets/optical_list_controls.dart';
import '../../core/widgets/optical_row_anchor.dart';
import '../../core/widgets/live_liquid_glass.dart';
import '../../core/widgets/menu_activity.dart';
import '../vpn/app_controller.dart';
import 'server_information_screen.dart';
import 'aether_profile_screen.dart';

String _profileText(BuildContext context, String en, String fa) =>
    Localizations.localeOf(context).languageCode == 'fa' ? fa : en;

class ServersScreen extends ConsumerStatefulWidget {
  const ServersScreen({super.key, this.liveHeaderBackdrop = false});

  final bool liveHeaderBackdrop;

  @override
  ConsumerState<ServersScreen> createState() => _ServersScreenState();
}

class _ServersScreenState extends ConsumerState<ServersScreen>
    with TickerProviderStateMixin {
  static final _hasCountryCode = RegExp(r'^[A-Za-z]{2}$');
  final _headerKey = GlobalKey();
  final _scrollController = ScrollController();
  // Header 4.5 and its independent button 2.4 share the raw input, not optics.
  final _listSource = OpticalBackdropSource(
    sharedBlurSigma: 4.5,
    regionalBlurSigmas: const [4.5, 2.4],
  );
  bool _reordering = false;
  final _touchedGroups = <String>{};
  bool _subscriptionExpanded = true;
  bool _aetherExpanded = true;
  late final _subscriptionExpansion = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 320),
  );
  late final _aetherExpansion = AnimationController(
    vsync: this,
    value: 1,
    duration: const Duration(milliseconds: 320),
  );
  AnimationController? _revealing;
  double _revealStart = 0, _revealTarget = 0;
  String? _draggingId;
  int? _reorderPointer;
  final _rowPointers = <String, int>{};
  final _rowLinks = <String, OpticalRowLink>{};
  final _rowMenuKeys = <String, GlobalKey>{};
  late final _reorderPulse = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );
  late final _opticalMotion = Listenable.merge([
    _scrollController,
    _reorderPulse,
  ]);
  Rect? _menuAnchor;
  ServerInfo? _serverActionsTarget;

  @override
  void initState() {
    super.initState();
    liveGlassReadyListenable.addListener(_opticsReadyChanged);
    _subscriptionExpansion.addListener(_groupFrame);
    _aetherExpansion.addListener(_groupFrame);
    unawaited(_restoreGroups());
  }

  Future<void> _restoreGroups() async {
    try {
      final saved = await NirangNative.loadServerGroups();
      if (!mounted) return;
      if (!_touchedGroups.contains('aether') && saved['aether'] == false) {
        _aetherExpanded = false;
        _aetherExpansion.value = 0;
      }
      if (!_touchedGroups.contains('subscription') &&
          saved['subscription'] == false) {
        _subscriptionExpanded = false;
        _subscriptionExpansion.value = 0;
      }
    } catch (error) {
      debugPrint('Could not restore server groups: ${error.runtimeType}');
    }
  }

  void _groupFrame() {
    if (!mounted) return;
    setState(() {});
    _listSource.invalidate();
    final animation = _revealing;
    if (animation == null) return;
    final desired = ui.lerpDouble(
      _revealStart,
      _revealTarget,
      Curves.easeInOutCubic.transform(animation.value),
    )!;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients || _reordering) return;
      _scrollController.jumpTo(
        desired.clamp(0.0, _scrollController.position.maxScrollExtent),
      );
    });
    if (animation.isCompleted) _revealing = null;
  }

  void _toggleGroup(bool aether, int count) {
    if (_reordering) return;
    final animation = aether ? _aetherExpansion : _subscriptionExpansion;
    final opening = aether ? !_aetherExpanded : !_subscriptionExpanded;
    _revealing = null;
    if (opening && _scrollController.hasClients) {
      final subscriptionCount =
          ref
              .read(appControllerProvider)
              .asData
              ?.value
              .servers
              .where((s) => s.profileKind != 'aether')
              .length ??
          0;
      final headerTop =
          MediaQuery.paddingOf(context).top +
          80 +
          (aether
              ? serverRowExtent +
                    subscriptionCount *
                        serverRowExtent *
                        Curves.easeInOutCubic.transform(
                          _subscriptionExpansion.value,
                        )
              : 0);
      _revealStart = _scrollController.offset;
      _revealTarget = math.max(
        _revealStart,
        headerTop +
            serverRowExtent * (1 + math.min(count, 3)) +
            24 -
            _scrollController.position.viewportDimension,
      );
      if (_revealTarget > _revealStart) _revealing = animation;
    }
    setState(() {
      if (aether) {
        _aetherExpanded = opening;
      } else {
        _subscriptionExpanded = opening;
      }
    });
    final group = aether ? 'aether' : 'subscription';
    _touchedGroups.add(group);
    unawaited(
      NirangNative.saveServerGroup(group, opening).catchError((Object error) {
        debugPrint('Could not save server group: ${error.runtimeType}');
      }),
    );
    opening ? animation.forward() : animation.reverse();
  }

  void _opticsReadyChanged() {
    if (mounted) setState(() {});
  }

  void _rowPressedMotion(String id, bool active) {
    _rowLinks[id]?.pressFrame(active);
    if (!liveGlassReadyListenable.value) return;
    _listSource.invalidate();
  }

  void _finishReorder() {
    if (!mounted || !_reordering) return;
    _reorderPulse.stop();
    setState(() {
      _reordering = false;
      _draggingId = null;
      _reorderPointer = null;
    });
  }

  Widget _rowControl(
    BuildContext context,
    AppController controller,
    ServerInfo server, {
    required bool isPinging,
  }) => KeyedSubtree(
    key: ValueKey('server-menu-${server.id}'),
    child: LiquidActionMenu<String>(
      key: _rowMenuKeys[server.id],
      serverActions: true,
      tooltip: context.s('serverActions'),
      items: [
        LiquidActionItem(
          value: 'select',
          label: context.s('select'),
          icon: Icons.check_circle_outline_rounded,
        ),
        LiquidActionItem(
          value: 'ping',
          label: context.s('testLatency'),
          icon: Icons.network_ping_rounded,
          enabled: !isPinging,
        ),
        if (server.profileKind == 'aether')
          LiquidActionItem(
            value: 'aether',
            label: _profileText(context, 'Aether settings', 'تنظیمات Aether'),
            icon: Icons.tune_rounded,
          ),
        if (server.profileKind != 'aether')
          LiquidActionItem(
            value: 'info',
            label: context.s('serverInformation'),
            icon: Icons.info_outline_rounded,
          ),
        LiquidActionItem(
          value: 'delete',
          label: context.s('delete'),
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
      onSelected: (action) =>
          unawaited(_handleAction(context, controller, server, action)),
      fallback: IconButton(
        tooltip: context.s('serverActions'),
        onPressed: () => _serverActions(server),
        icon: const Icon(Icons.more_vert_rounded),
      ),
    ),
  );

  void _openMenu(Rect globalAnchor) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final origin = box.localToGlobal(Offset.zero);
    setState(() => _menuAnchor = globalAnchor.shift(-origin));
  }

  @override
  void dispose() {
    final links = _rowLinks.values.toList();
    _rowLinks.clear();
    for (final link in links) {
      link.dispose();
    }
    _subscriptionExpansion.dispose();
    _aetherExpansion.dispose();
    _reorderPulse.dispose();
    _scrollController.dispose();
    liveGlassReadyListenable.removeListener(_opticsReadyChanged);
    _listSource.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = ref.watch(
      appControllerProvider.select((value) {
        final app = value.asData?.value;
        return (
          servers: app?.servers ?? const <ServerInfo>[],
          isPinging: app?.isPinging ?? false,
          isRefreshing: app?.isRefreshing ?? false,
          configured: app?.subscriptionConfigured ?? false,
          performanceMode: app?.settings.performanceMode ?? false,
          connection: app?.connection ?? const ConnectionInfo(),
        );
      }),
    );
    final app = AppSnapshot(
      servers: view.servers,
      isPinging: view.isPinging,
      isRefreshing: view.isRefreshing,
      subscriptionConfigured: view.configured,
      connection: view.connection,
      settings: NativeSettings(performanceMode: view.performanceMode),
    );
    final controller = ref.read(appControllerProvider.notifier);
    final optical =
        !view.performanceMode &&
        liveGlassReadyListenable.value &&
        !MediaQuery.highContrastOf(context);
    final nativeHeader =
        optical &&
        widget.liveHeaderBackdrop &&
        ui.ImageFilter.isShaderFilterSupported;
    const headerHeight = 64.0;
    // Header slots share the existing fixed geometry with the optical stage.
    // Collapsing removes both the cards and their controls from that geometry.
    final subscription = app.servers
        .where((s) => s.profileKind != 'aether')
        .toList();
    final aether = app.servers.where((s) => s.profileKind == 'aether').toList();
    final subscriptionFactor = Curves.easeInOutCubic.transform(
      _subscriptionExpansion.value,
    );
    final aetherFactor = Curves.easeInOutCubic.transform(
      _aetherExpansion.value,
    );
    final entries = <ServerInfo?>[];
    final rowExtents = <double>[];
    // Reveal a normal-height prefix and one partial tail, rather than crushing
    // every row toward zero height. Near zero the latter mounts an entire large
    // subscription in one viewport, defeating sliver laziness during animation.
    void appendGroup(List<ServerInfo> rows, double factor) {
      entries.add(null);
      rowExtents.add(serverRowExtent);
      final revealedRows = rows.length * factor;
      final count = revealedRows.ceil().clamp(0, rows.length);
      for (var index = 0; index < count; index++) {
        entries.add(rows[index]);
        rowExtents.add(
          serverRowExtent * (revealedRows - index).clamp(0.0, 1.0),
        );
      }
    }

    appendGroup(subscription, subscriptionFactor);
    final aetherHeaderIndex = entries.length;
    appendGroup(aether, aetherFactor);
    final animatingGroups =
        _subscriptionExpansion.isAnimating || _aetherExpansion.isAnimating;
    final chromeTop = MediaQuery.paddingOf(context).top;
    final rowOptical = optical;
    final knownServerIds = {for (final server in app.servers) server.id};
    _rowLinks.removeWhere((id, link) {
      if (knownServerIds.contains(id)) return false;
      link.dispose();
      return true;
    });
    _rowMenuKeys.removeWhere((id, _) => !knownServerIds.contains(id));
    _rowPointers.removeWhere((id, _) => !knownServerIds.contains(id));
    for (final server in app.servers) {
      _rowLinks.putIfAbsent(server.id, OpticalRowLink.new);
      _rowMenuKeys.putIfAbsent(server.id, GlobalKey.new);
    }
    final rowControls = rowOptical
        ? <Widget>[
            for (var slot = 0; slot < entries.length; slot++)
              if (entries[slot] == null)
                SizedBox(key: ValueKey('server-group-control-$slot'))
              else ...[
                for (final server in [entries[slot]!])
                  KeyedSubtree(
                    key: ValueKey(server.id),
                    child: _draggingId == server.id
                        ? const SizedBox.square(dimension: 44)
                        : OpticalControlFollow(
                            link: _rowLinks[server.id]!,
                            enabled: _reordering,
                            motion: _reorderPulse,
                            // Keep free overflow above adjacent cards, but retain the
                            // static decorative paint while its outer position changes.
                            child: OpticalPaintObserver(
                              onPaint: _listSource.invalidate,
                              child: Builder(
                                builder: (context) => _rowControl(
                                  context,
                                  controller,
                                  server,
                                  isPinging: app.isPinging,
                                ),
                              ),
                            ),
                          ),
                  ),
              ],
          ]
        : const <Widget>[];
    final backdrop = Stack(
      children: [
        Positioned.fill(
          child: SizedBox.expand(
            child: Stack(
              children: [
                Positioned.fill(
                  child: RepaintBoundary(
                    child: glass.GlassBackdropGroup(
                      child: DecoratedBox(
                        decoration: NirangVisualEffects.shellBackground(
                          Theme.of(context),
                          reducedEffects: view.performanceMode,
                        ),
                        child: Builder(
                          // The moving proxy must stay inside the list's
                          // capture boundary. A route-root proxy required a
                          // replacement lens and changed the entire matte
                          // membership at drag start/drop.
                          builder: (context) => ReorderableListView.builder(
                            scrollController: _scrollController,
                            itemExtent: animatingGroups
                                ? null
                                : serverRowExtent,
                            itemExtentBuilder: animatingGroups
                                ? (index, _) => rowExtents[index]
                                : null,
                            dragBoundaryProvider: (listContext) =>
                                _ServerGroupDragBoundary(() {
                                  final box =
                                      context.findRenderObject()! as RenderBox;
                                  final origin = box.localToGlobal(Offset.zero);
                                  final isAether = aether.any(
                                    (s) => s.id == _draggingId,
                                  );
                                  final first = isAether
                                      ? aetherHeaderIndex + 1
                                      : 1;
                                  final end = isAether
                                      ? entries.length
                                      : aetherHeaderIndex;
                                  final offset = _scrollController.hasClients
                                      ? _scrollController.offset
                                      : 0.0;
                                  final top =
                                      origin.dy +
                                      chromeTop +
                                      headerHeight +
                                      16 -
                                      offset +
                                      rowExtents
                                          .take(first)
                                          .fold(0.0, (a, b) => a + b);
                                  final height = rowExtents
                                      .skip(first)
                                      .take(end - first)
                                      .fold(0.0, (a, b) => a + b);
                                  return Rect.fromLTWH(
                                    origin.dx + 8,
                                    top,
                                    box.size.width - 16,
                                    math.max(serverRowExtent, height),
                                  );
                                }),
                            onReorderStart: (index) {
                              setState(() {
                                _reordering = true;
                                _draggingId = entries[index]?.id;
                                _reorderPointer = _rowPointers[_draggingId];
                              });
                              if (optical) _reorderPulse.repeat();
                            },
                            scrollCacheExtent: const ScrollCacheExtent.pixels(
                              360,
                            ),
                            buildDefaultDragHandles: false,
                            itemCount: entries.length,
                            padding: EdgeInsets.fromLTRB(
                              8,
                              chromeTop + headerHeight + 16,
                              8,
                              MediaQuery.paddingOf(context).bottom + 16,
                            ),
                            onReorderItem: (oldIndex, newIndex) {
                              final moving = entries[oldIndex];
                              final target = entries[newIndex];
                              if (moving == null ||
                                  target == null ||
                                  (moving.profileKind == 'aether') !=
                                      (target.profileKind == 'aether')) {
                                return;
                              }
                              final sourceIndex = app.servers.indexOf(moving);
                              final targetIndex = app.servers.indexOf(target);
                              unawaited(
                                _perform(
                                  context,
                                  () => controller.reorderServers(
                                    sourceIndex,
                                    targetIndex > sourceIndex
                                        ? targetIndex + 1
                                        : targetIndex,
                                  ),
                                ),
                              );
                            },
                            proxyDecorator: (child, index, animation) =>
                                _ReorderProxyLifetime(
                                  animation: animation,
                                  onRemoved: _finishReorder,
                                  child: _ReorderMenuScope(
                                    child: view.performanceMode
                                        ? child
                                        : AnimatedBuilder(
                                            animation: animation,
                                            builder: (context, _) {
                                              final pressed = Curves
                                                  .easeOutCubic
                                                  .transform(animation.value);
                                              return Transform.translate(
                                                offset: Offset(0, pressed * 2),
                                                child: Transform.scale(
                                                  scale: 1 - (pressed * .015),
                                                  child: child,
                                                ),
                                              );
                                            },
                                          ),
                                  ),
                                ),
                            itemBuilder: (context, index) {
                              if (entries[index] == null) {
                                final isAether = index == aetherHeaderIndex;
                                return _groupHeader(
                                  context,
                                  isAether,
                                  isAether
                                      ? aether.length
                                      : subscription.length,
                                );
                              }
                              final server = entries[index]!;
                              final hasCountryFlag = _hasCountryCode.hasMatch(
                                server.country.trim(),
                              );
                              return ClipRect(
                                key: ValueKey(server.id),
                                clipBehavior:
                                    rowExtents[index] < serverRowExtent
                                    ? Clip.hardEdge
                                    : Clip.none,
                                child: OverflowBox(
                                  alignment: Alignment.topCenter,
                                  minHeight: serverRowExtent,
                                  maxHeight: serverRowExtent,
                                  child: Padding(
                                    padding: const EdgeInsets.only(bottom: 5),
                                    child: OpticalPaintObserver(
                                      onPaint: _listSource.invalidate,
                                      child: ReorderableDelayedDragStartListener(
                                        index: index,
                                        enabled: !animatingGroups,
                                        child: _PressScale(
                                          enabled: !view.performanceMode,
                                          onPointerStarted: (pointer) =>
                                              _rowPointers[server.id] = pointer,
                                          onMotion: (active) =>
                                              _rowPressedMotion(
                                                server.id,
                                                active,
                                              ),
                                          child: AnimatedContainer(
                                            duration: Duration(
                                              milliseconds: view.performanceMode
                                                  ? 85
                                                  : 140,
                                            ),
                                            curve: Curves.easeOutCubic,
                                            decoration: BoxDecoration(
                                              color: server.selected
                                                  ? Theme.of(context)
                                                        .colorScheme
                                                        .primaryContainer
                                                        .withValues(alpha: .26)
                                                  : Theme.of(context)
                                                        .colorScheme
                                                        .surfaceContainerLow
                                                        .withValues(alpha: .42),
                                              borderRadius:
                                                  BorderRadius.circular(26),
                                              border: Border.all(
                                                color: server.selected
                                                    ? Theme.of(context)
                                                          .colorScheme
                                                          .primary
                                                          .withValues(
                                                            alpha: .28,
                                                          )
                                                    : Theme.of(context)
                                                          .colorScheme
                                                          .outlineVariant
                                                          .withValues(
                                                            alpha: .22,
                                                          ),
                                              ),
                                            ),
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(26),
                                              child: Material(
                                                type: MaterialType.transparency,
                                                child: ListTile(
                                                  minLeadingWidth: 26,
                                                  horizontalTitleGap: 12,
                                                  contentPadding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 12,
                                                        vertical: 1,
                                                      ),
                                                  splashColor: Theme.of(context)
                                                      .colorScheme
                                                      .primary
                                                      .withValues(alpha: .10),
                                                  leading: _SelectionIndicator(
                                                    selected: server.selected,
                                                    reducedEffects:
                                                        view.performanceMode,
                                                  ),
                                                  title: Row(
                                                    children: [
                                                      if (server.profileKind ==
                                                          'aether')
                                                        Row(
                                                          mainAxisSize:
                                                              MainAxisSize.min,
                                                          textDirection:
                                                              TextDirection.ltr,
                                                          children: [
                                                            if (hasCountryFlag) ...[
                                                              CountryFlagBadge(
                                                                countryCode:
                                                                    server
                                                                        .country,
                                                                width: 25,
                                                                height: 18,
                                                              ),
                                                              if (server
                                                                  .psiphonEnabled)
                                                                const SizedBox(
                                                                  width: 6,
                                                                ),
                                                            ],
                                                            if (server
                                                                .psiphonEnabled)
                                                              PsiphonBrandIcon(
                                                                key: ValueKey(
                                                                  'aether-brand-${server.id}',
                                                                ),
                                                              )
                                                            else if (!hasCountryFlag)
                                                              const Icon(
                                                                Icons
                                                                    .public_rounded,
                                                                size: 20,
                                                              ),
                                                          ],
                                                        )
                                                      else
                                                        CountryFlagBadge(
                                                          countryCode:
                                                              server.country,
                                                          width: 25,
                                                          height: 18,
                                                        ),
                                                      const SizedBox(width: 8),
                                                      Expanded(
                                                        child: ServerNameText(
                                                          server.name,
                                                          maxLines: 1,
                                                          style: Theme.of(context)
                                                              .textTheme
                                                              .bodyLarge
                                                              ?.copyWith(
                                                                fontSize: 15,
                                                                letterSpacing:
                                                                    0,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                              ),
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                  subtitle: Text(
                                                    server.profileKind == 'uri'
                                                        ? '${server.protocol}  ${server.transport}'
                                                        : '${server.engine} · ${server.profileKind == 'json' ? 'JSON' : server.transport}',
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                  trailing: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      _Latency(server: server),
                                                      const SizedBox(width: 10),
                                                      if (rowOptical)
                                                        OpticalRowAnchor(
                                                          link:
                                                              _rowLinks[server
                                                                  .id]!,
                                                          child: Builder(
                                                            builder: (rowContext) =>
                                                                _ReorderMenuScope.of(
                                                                  rowContext,
                                                                )
                                                                ? SizedBox.square(
                                                                    dimension:
                                                                        44,
                                                                    child: OverflowBox(
                                                                      minWidth:
                                                                          44,
                                                                      maxWidth:
                                                                          44,
                                                                      minHeight:
                                                                          44,
                                                                      maxHeight:
                                                                          44,
                                                                      child: _rowControl(
                                                                        rowContext,
                                                                        controller,
                                                                        server,
                                                                        isPinging:
                                                                            app.isPinging,
                                                                      ),
                                                                    ),
                                                                  )
                                                                : const SizedBox(
                                                                    width: 44,
                                                                    height: 44,
                                                                  ),
                                                          ),
                                                        )
                                                      else
                                                        SizedBox.square(
                                                          dimension: 44,
                                                          child: OverflowBox(
                                                            minWidth: 44,
                                                            maxWidth: 44,
                                                            minHeight: 44,
                                                            maxHeight: 44,
                                                            child: _rowControl(
                                                              context,
                                                              controller,
                                                              server,
                                                              isPinging:
                                                                  app.isPinging,
                                                            ),
                                                          ),
                                                        ),
                                                    ],
                                                  ),
                                                  onTap: () => _perform(
                                                    context,
                                                    () =>
                                                        controller.selectServer(
                                                          server.id,
                                                        ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (rowOptical)
          Positioned.fill(
            child: ClipRect(
              child: OpticalListControls(
                scroll: _scrollController,
                paddingTop: chromeTop + headerHeight + 16,
                controls: rowControls,
                rowExtents: rowExtents,
                retainedControlKey: _draggingId == null
                    ? null
                    : ValueKey(_draggingId!),
                stageBuilder: (controls) => controls,
              ),
            ),
          ),
      ],
    );
    final page = Stack(
      children: [
        Positioned.fill(
          // Painted controls and list now form one display list. Capture only
          // the header region, without a second snapshot/composite or a cached
          // underlay whose paint can lag behind the scrolling list.
          child: OpticalBackdropBoundary(
            source: _listSource,
            child: Overlay.wrap(child: backdrop),
          ),
        ),
        Positioned(
          top: chromeTop + 6,
          left: 5,
          right: 5,
          // Optical transparency is not input transparency: the complete fixed
          // header owns pointer hits, including empty space between its controls.
          child: Listener(
            behavior: HitTestBehavior.opaque,
            child: OpticalBackdropCapture(
              source: _listSource,
              sampleRegion: Rect.fromLTWH(
                0,
                chromeTop + 6 - 96,
                MediaQuery.sizeOf(context).width,
                headerHeight + 192,
              ),
              motion: _opticalMotion,
              enabled: optical,
              liveBackdrop: nativeHeader,
              child: _ServersGlassHeader(
                key: _headerKey,
                height: headerHeight,
                serverCount: app.servers.length,
                isPinging: app.isPinging,
                isRefreshing: app.isRefreshing,
                reducedEffects: view.performanceMode,
                onMenu: _openMenu,
                items: [
                  LiquidActionItem(
                    value: _ServerPageAction.restart,
                    label: context.s('restartService'),
                    icon: Icons.restart_alt_rounded,
                    enabled: app.connection.isConnected,
                  ),
                  LiquidActionItem(
                    value: _ServerPageAction.sort,
                    label: context.s('sortByTestResults'),
                    icon: Icons.sort_rounded,
                    enabled: app.servers.isNotEmpty,
                  ),
                  LiquidActionItem(
                    value: _ServerPageAction.tcpDelay,
                    label: context.s('testTcpDelays'),
                    icon: Icons.cable_rounded,
                    enabled: app.servers.isNotEmpty && !app.isPinging,
                  ),
                  LiquidActionItem(
                    value: _ServerPageAction.realDelay,
                    label: context.s('testRealDelays'),
                    icon: Icons.network_ping_rounded,
                    enabled: app.servers.isNotEmpty && !app.isPinging,
                  ),
                  LiquidActionItem(
                    value: _ServerPageAction.refresh,
                    label: context.s('refresh'),
                    icon: Icons.sync_rounded,
                    enabled: !app.isRefreshing,
                  ),
                ],
                onSelected: (action) => unawaited(
                  _performServerPageAction(context, controller, action),
                ),
              ),
            ),
          ),
        ),
        if (_menuAnchor case final anchor?)
          Positioned.fill(
            child: MenuActivityScope(
              child: _buildServerPageActions(context, controller, app, anchor),
            ),
          ),
        if (_serverActionsTarget case final server?)
          Positioned.fill(
            child: MenuActivityScope(
              child: _ServerActionsSheetOverlay(
                server: server,
                performanceMode: view.performanceMode,
                onClosed: (action) {
                  if (mounted) {
                    setState(() => _serverActionsTarget = null);
                  }
                  if (action != null && context.mounted) {
                    unawaited(
                      _handleAction(context, controller, server, action),
                    );
                  }
                },
              ),
            ),
          ),
      ],
    );
    return Listener(
      onPointerCancel: (event) {
        if (event.pointer == _reorderPointer) _finishReorder();
      },
      child: nativeHeader ? LiveGlassViewport(child: page) : page,
    );
  }

  Widget _groupHeader(BuildContext context, bool aether, int count) {
    final expanded = aether ? _aetherExpanded : _subscriptionExpanded;
    final reduced = ref.watch(performanceModeProvider);
    return Padding(
      key: ValueKey('server-group-row-${aether ? 'aether' : 'subscription'}'),
      padding: const EdgeInsets.fromLTRB(2, 6, 2, 8),
      child: ClaySurface(
        radius: 26,
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: Material(
          type: MaterialType.transparency,
          borderRadius: BorderRadius.circular(26),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  key: ValueKey(
                    'server-group-${aether ? 'aether' : 'subscription'}',
                  ),
                  borderRadius: BorderRadius.circular(26),
                  onTap: _reordering ? null : () => _toggleGroup(aether, count),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        AnimatedRotation(
                          turns: expanded
                              ? .25
                              : (Directionality.of(context) == TextDirection.rtl
                                    ? .5
                                    : 0),
                          duration: const Duration(milliseconds: 240),
                          child: const Icon(
                            Icons.chevron_right_rounded,
                            textDirection: TextDirection.ltr,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            aether
                                ? 'Aether'
                                : _profileText(
                                    context,
                                    'Subscription servers',
                                    'سرورهای اشتراک',
                                  ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          '$count',
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (aether)
                IconButton(
                  key: const ValueKey('aether-group-info'),
                  tooltip: _profileText(context, 'About Aether', 'دربارهٔ اتر'),
                  onPressed: () => showNirangDialog<void>(
                    context: context,
                    builder: (context) => NirangAlertDialog(
                      title: Text(
                        _profileText(
                          context,
                          'Aether connections',
                          'اتصال‌های اتر',
                        ),
                      ),
                      content: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _profileText(
                              context,
                              'These are personal connection paths, separate from subscription servers. Customize them here. They have no nira subscription quota; speed and availability depend on your network and the service provider.',
                              'این‌ها مسیرهای اتصال شخصی‌اند و از سرورهای اشتراک جدا هستند؛ می‌تونی همین‌جا شخصی‌سازی‌شون کنی. سقف حجمِ اشتراک نیرا روی آن‌ها اعمال نمی‌شه؛ سرعت و دسترسی به اینترنت شما و سرویس‌دهنده بستگی داره.',
                            ),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                Icons.lightbulb_outline_rounded,
                                size: 19,
                                color: context.semanticColors.warning,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _profileText(
                                    context,
                                    'Having trouble connecting? Run Scan IP in Aether settings, then try the latest SNI announced on the niraNG Telegram channel.',
                                    'اگر وصل نمی‌شی، در تنظیمات اتر «اسکن IP» رو بزن. بعد جدیدترین SNI اعلام‌شده در کانال تلگرام نیرا رو امتحان کن.',
                                  ),
                                  style: Theme.of(context).textTheme.bodyMedium
                                      ?.copyWith(
                                        color: context.semanticColors.warning,
                                        height: 1.55,
                                      ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: Text(context.s('close')),
                        ),
                      ],
                    ),
                  ),
                  icon: const Icon(Icons.info_outline_rounded, size: 20),
                  visualDensity: VisualDensity.compact,
                ),
              if (aether)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: _PressScale(
                    enabled: !reduced,
                    child: TextButton.icon(
                      key: const ValueKey('add-aether-profile'),
                      style: TextButton.styleFrom(
                        shape: const StadiumBorder(),
                        minimumSize: const Size(48, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      onPressed: _reordering ? null : () => _openAether(),
                      icon: const Icon(Icons.add_rounded, size: 20),
                      label: Text(_profileText(context, 'Add', 'افزودن')),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openAether([ServerInfo? server]) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        settings: const RouteSettings(name: '/aether-profile'),
        builder: (_) => AetherProfileScreen(server: server),
      ),
    );
    if (changed == true && mounted) {
      await _perform(
        context,
        ref.read(appControllerProvider.notifier).reloadServers,
      );
    }
  }

  Widget _buildServerPageActions(
    BuildContext context,
    AppController controller,
    AppSnapshot app,
    Rect anchor,
  ) {
    final size = MediaQuery.sizeOf(context);
    final menuWidth = (size.width - 16).clamp(220.0, 292.0).toDouble();
    final maxLeft = (size.width - menuWidth - 8).clamp(8.0, double.infinity);
    final maxTop = (size.height - 360).clamp(8.0, double.infinity);
    final left = (anchor.right - menuWidth + 8).clamp(8.0, maxLeft);
    final anchoredTop = anchor.bottom + 5;
    final top = anchoredTop.clamp(8.0, maxTop);
    return _ServerPageActionsPopover(
      left: left,
      top: top,
      width: menuWidth,
      app: app,
      onClosed: (action) {
        if (mounted) {
          setState(() => _menuAnchor = null);
        }
        if (action != null && context.mounted) {
          unawaited(_performServerPageAction(context, controller, action));
        }
      },
    );
  }

  Future<void> _performServerPageAction(
    BuildContext context,
    AppController controller,
    _ServerPageAction action,
  ) async {
    switch (action) {
      case _ServerPageAction.restart:
        await _perform(context, controller.restartService);
      case _ServerPageAction.sort:
        await _perform(context, controller.sortServersByLatency);
      case _ServerPageAction.realDelay:
        await _perform(context, controller.pingAll);
      case _ServerPageAction.tcpDelay:
        await _perform(context, controller.tcpPingAll);
      case _ServerPageAction.refresh:
        await _perform(context, controller.refreshSubscription);
    }
  }

  void _serverActions(ServerInfo server) {
    if (_serverActionsTarget != null) return;
    setState(() => _serverActionsTarget = server);
  }

  Future<void> _handleAction(
    BuildContext context,
    AppController controller,
    ServerInfo server,
    String action,
  ) async {
    switch (action) {
      case 'aether':
        await _openAether(server);
      case 'select':
        await _perform(context, () => controller.selectServer(server.id));
      case 'ping':
        await _perform(context, () => controller.pingServer(server.id));
      case 'info':
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: '/server-information'),
            builder: (_) => ServerInformationScreen(server: server),
          ),
        );
      case 'delete':
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => NirangAlertDialog(
            title: Text(context.s('deleteServer')),
            content: Text('${context.s('deleteServerBody')}\n\n${server.name}'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.s('cancel')),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.s('delete')),
              ),
            ],
          ),
        );
        if (confirmed == true && context.mounted) {
          await _perform(context, () => controller.deleteServer(server.id));
        }
    }
  }
}

class _ServerActionsSheetOverlay extends StatefulWidget {
  const _ServerActionsSheetOverlay({
    required this.server,
    required this.performanceMode,
    required this.onClosed,
  });

  final ServerInfo server;
  final bool performanceMode;
  final ValueChanged<String?> onClosed;

  @override
  State<_ServerActionsSheetOverlay> createState() =>
      _ServerActionsSheetOverlayState();
}

class _ServerActionsSheetOverlayState extends State<_ServerActionsSheetOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: widget.performanceMode ? 90 : 190),
    reverseDuration: Duration(milliseconds: widget.performanceMode ? 70 : 140),
  );
  bool _closing = false;
  bool _glassReady = false;

  @override
  void initState() {
    super.initState();
    _primeGlass();
  }

  Future<void> _primeGlass() async {
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || _closing) return;
    setState(() => _glassReady = true);
    _animation.forward();
  }

  Future<void> _close([String? action]) async {
    if (_closing) return;
    _closing = true;
    await _animation.reverse();
    widget.onClosed(action);
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final motion = CurvedAnimation(
      parent: _animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return Stack(
      children: [
        Positioned.fill(
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => _close(),
          ),
        ),
        Positioned(
          left: 8,
          right: 8,
          bottom: 4,
          child: SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: 2),
            child: GlassSurface(
              key: const ValueKey('server-actions-bottom-sheet-surface'),
              radius: 28,
              visibility: _glassReady ? 1 : 0,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, .025),
                  end: Offset.zero,
                ).animate(motion),
                child: FadeTransition(
                  opacity: motion,
                  child: Material(
                    color: Colors.transparent,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 34,
                            height: 4,
                            margin: const EdgeInsets.only(bottom: 7),
                            decoration: BoxDecoration(
                              color: Theme.of(
                                context,
                              ).colorScheme.outline.withValues(alpha: .48),
                              borderRadius: BorderRadius.circular(99),
                            ),
                          ),
                          ListTile(
                            leading: const Icon(
                              Icons.check_circle_outline_rounded,
                            ),
                            title: Text(context.s('select')),
                            onTap: () => _close('select'),
                          ),
                          ListTile(
                            leading: const Icon(Icons.network_ping_rounded),
                            title: Text(context.s('testLatency')),
                            onTap: () => _close('ping'),
                          ),
                          if (widget.server.profileKind == 'aether')
                            ListTile(
                              leading: const Icon(Icons.tune_rounded),
                              title: Text(
                                _profileText(
                                  context,
                                  'Aether settings',
                                  'تنظیمات Aether',
                                ),
                              ),
                              onTap: () => _close('aether'),
                            ),
                          if (widget.server.profileKind != 'aether')
                            ListTile(
                              leading: const Icon(Icons.info_outline_rounded),
                              title: Text(context.s('serverInformation')),
                              onTap: () => _close('info'),
                            ),
                          ListTile(
                            leading: Icon(
                              Icons.delete_outline_rounded,
                              color: Theme.of(context).colorScheme.error,
                            ),
                            title: Text(
                              context.s('delete'),
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                            onTap: () => _close('delete'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _PressScale extends StatefulWidget {
  const _PressScale({
    required this.enabled,
    required this.child,
    this.onMotion,
    this.onPointerStarted,
  });

  final bool enabled;
  final Widget child;
  final ValueChanged<bool>? onMotion;
  final ValueChanged<int>? onPointerStarted;

  @override
  State<_PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<_PressScale>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 70),
    reverseDuration: const Duration(milliseconds: 125),
  );
  late final _motion = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOut,
    reverseCurve: Curves.easeOutBack,
  );
  bool _pressed = false;
  int? _pressPointer;
  Offset? _pressOrigin;

  @override
  void initState() {
    super.initState();
    _motion.addListener(_notifyMotion);
  }

  void _notifyMotion() => widget.onMotion?.call(_motion.value != 0);

  void _pointerDown(PointerDownEvent event) {
    // ReorderableDelayedDragStartListener replaces its recognizer on every
    // down, even when the tap-depth animation already follows another finger.
    widget.onPointerStarted?.call(event.pointer);
    if (_pressPointer != null) return;
    _pressPointer = event.pointer;
    _pressOrigin = event.position;
    _setPressed(true);
  }

  void _pointerMove(PointerMoveEvent event) {
    if (event.pointer != _pressPointer || _pressOrigin == null) return;
    if ((event.position - _pressOrigin!).distance > kTouchSlop) {
      // A real scroll must not carry the row's tap deformation until finger-up.
      // The row and its optical coordinates return together during the drag.
      _setPressed(false);
    }
  }

  void _pointerEnd(PointerEvent event) {
    if (event.pointer != _pressPointer) return;
    _pressPointer = null;
    _pressOrigin = null;
    _setPressed(false);
  }

  void _setPressed(bool value) {
    if (!widget.enabled || _pressed == value) return;
    _pressed = value;
    value ? _controller.forward() : _controller.reverse();
  }

  @override
  void didUpdateWidget(covariant _PressScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _pressed = false;
      _pressPointer = null;
      _pressOrigin = null;
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    widget.onMotion?.call(false);
    _motion.removeListener(_notifyMotion);
    _motion.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      _pressed = false;
      return widget.child;
    }
    return Listener(
      onPointerDown: _pointerDown,
      onPointerMove: _pointerMove,
      onPointerUp: _pointerEnd,
      onPointerCancel: _pointerEnd,
      child: AnimatedBuilder(
        animation: _motion,
        child: glass.GlassMotionSync(motion: _motion, child: widget.child),
        builder: (context, child) => Transform.scale(
          scale: 1 - .018 * _motion.value,
          child: FractionalTranslation(
            translation: Offset(0, .012 * _motion.value),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _ServersGlassHeader extends StatefulWidget {
  const _ServersGlassHeader({
    super.key,
    required this.height,
    required this.serverCount,
    required this.isPinging,
    required this.isRefreshing,
    required this.reducedEffects,
    required this.onMenu,
    required this.items,
    required this.onSelected,
  });

  final double height;
  final int serverCount;
  final bool isPinging;
  final bool isRefreshing;
  final bool reducedEffects;
  final ValueChanged<Rect> onMenu;
  final List<LiquidActionItem<_ServerPageAction>> items;
  final ValueChanged<_ServerPageAction> onSelected;

  @override
  State<_ServersGlassHeader> createState() => _ServersGlassHeaderState();
}

class _ServersGlassHeaderState extends State<_ServersGlassHeader> {
  final _menuKey = GlobalKey();

  void _openMenu() {
    final menuBox = _menuKey.currentContext?.findRenderObject() as RenderBox?;
    final headerBox = context.findRenderObject() as RenderBox?;
    if (menuBox == null || headerBox == null) return;
    final menuRect = menuBox.localToGlobal(Offset.zero) & menuBox.size;
    final headerRect = headerBox.localToGlobal(Offset.zero) & headerBox.size;
    widget.onMenu(
      Rect.fromLTRB(
        menuRect.left,
        menuRect.top,
        menuRect.right,
        headerRect.bottom,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      height: widget.height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: GlassSurface(
              radius: 26,
              showShadow: false,
              opticalSettings: liquidServerHeaderSettings(theme.brightness),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 14, end: 52),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    '${context.s('servers')} (${widget.serverCount})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Both optical passes sample the row stage. The trigger does not
          // refract the header and is free to stretch past the header's rim.
          PositionedDirectional(
            end: 4,
            top: (widget.height - 44) / 2,
            child: LiquidActionMenu<_ServerPageAction>(
              triggerSettings: liquidServerHeaderSettings(
                theme.brightness,
                trigger: true,
              ),
              tooltip: context.s('serverPageActions'),
              icon: const Icon(Icons.sort_rounded),
              items: widget.items,
              onSelected: widget.onSelected,
              fallback: IconButton(
                key: _menuKey,
                tooltip: context.s('serverPageActions'),
                onPressed: _openMenu,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.sort_rounded),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ServerPageActionsPopover extends StatefulWidget {
  const _ServerPageActionsPopover({
    required this.left,
    required this.top,
    required this.width,
    required this.app,
    required this.onClosed,
  });

  final double left;
  final double top;
  final double width;
  final AppSnapshot app;
  final ValueChanged<_ServerPageAction?> onClosed;

  @override
  State<_ServerPageActionsPopover> createState() =>
      _ServerPageActionsPopoverState();
}

class _ServerPageActionsPopoverState extends State<_ServerPageActionsPopover>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: Duration(
      milliseconds: widget.app.settings.performanceMode ? 90 : 170,
    ),
    reverseDuration: Duration(
      milliseconds: widget.app.settings.performanceMode ? 70 : 120,
    ),
  );
  bool _closing = false;
  bool _glassReady = false;

  @override
  void initState() {
    super.initState();
    _primeGlass();
  }

  Future<void> _primeGlass() async {
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || _closing) return;
    setState(() => _glassReady = true);
    _animation.forward();
  }

  Future<void> _close([_ServerPageAction? action]) async {
    if (_closing) return;
    _closing = true;
    await _animation.reverse();
    widget.onClosed(action);
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curved = CurvedAnimation(
      parent: _animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return Stack(
      children: [
        Positioned.fill(
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => _close(),
          ),
        ),
        Positioned(
          left: widget.left,
          top: widget.top,
          width: widget.width,
          child: SafeArea(
            // The anchor already includes the status/app-bar inset. Applying
            // it again pushes the fallback/performance menu into the list.
            top: false,
            child: GlassSurface(
              key: const ValueKey('server-page-actions-surface'),
              radius: 26,
              blur: GlassSurface.liquidBlur,
              darkBlur: GlassSurface.darkServersTopMenuBlur,
              visibility: _glassReady ? 1 : 0,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, -.018),
                  end: Offset.zero,
                ).animate(curved),
                child: FadeTransition(
                  opacity: curved,
                  child: Material(
                    color: Colors.transparent,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _ServerMenuTile(
                          icon: Icons.restart_alt_rounded,
                          label: context.s('restartService'),
                          enabled: widget.app.connection.isConnected,
                          onTap: () => _close(_ServerPageAction.restart),
                        ),
                        _ServerMenuTile(
                          icon: Icons.sort_rounded,
                          label: context.s('sortByTestResults'),
                          enabled: widget.app.servers.isNotEmpty,
                          onTap: () => _close(_ServerPageAction.sort),
                        ),
                        _ServerMenuTile(
                          icon: Icons.cable_rounded,
                          label: context.s('testTcpDelays'),
                          enabled:
                              widget.app.servers.isNotEmpty &&
                              !widget.app.isPinging,
                          onTap: () => _close(_ServerPageAction.tcpDelay),
                        ),
                        _ServerMenuTile(
                          icon: Icons.network_ping_rounded,
                          label: context.s('testRealDelays'),
                          enabled:
                              widget.app.servers.isNotEmpty &&
                              !widget.app.isPinging,
                          onTap: () => _close(_ServerPageAction.realDelay),
                        ),
                        _ServerMenuTile(
                          icon: Icons.sync_rounded,
                          label: context.s('refresh'),
                          enabled: !widget.app.isRefreshing,
                          onTap: () => _close(_ServerPageAction.refresh),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

enum _ServerPageAction { restart, sort, realDelay, tcpDelay, refresh }

class _ServerMenuTile extends StatelessWidget {
  const _ServerMenuTile({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    dense: true,
    visualDensity: VisualDensity.compact,
    leading: Icon(icon, size: 20),
    title: Text(label),
    enabled: enabled,
    onTap: enabled ? onTap : null,
  );
}

class _SelectionIndicator extends StatelessWidget {
  const _SelectionIndicator({
    required this.selected,
    required this.reducedEffects,
  });

  final bool selected;
  final bool reducedEffects;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: Duration(milliseconds: reducedEffects ? 85 : 140),
    width: 22,
    height: 22,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: selected
          ? Theme.of(context).colorScheme.primary
          : Colors.transparent,
      border: Border.all(
        width: selected ? 0 : 1.5,
        color: selected
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).colorScheme.outline,
      ),
    ),
    child: selected
        ? Icon(
            Icons.check_rounded,
            size: 15,
            color: Theme.of(context).colorScheme.onPrimary,
          )
        : null,
  );
}

class _Latency extends StatelessWidget {
  const _Latency({required this.server});
  final ServerInfo server;
  @override
  Widget build(BuildContext context) {
    if (server.status == 'testing') {
      return Text(
        context.s('testing'),
        style: TextStyle(color: Theme.of(context).colorScheme.primary),
      );
    }
    if (server.status == 'unavailable') {
      return Text(
        context.s('probeUnavailable'),
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
    }
    if (server.status == 'timeout') {
      return Text(
        context.s('timeout'),
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      );
    }
    if (server.status == 'failed') {
      return Text(
        context.s('failed'),
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      );
    }
    final ping = server.ping;
    if (ping == null) return const SizedBox.shrink();
    final color =
        slowPingColor(context, ping) ?? context.semanticColors.success;
    return SizedBox(
      width: 58,
      child: Text(
        '$ping ms',
        textAlign: TextAlign.end,
        style: TextStyle(color: color),
      ),
    );
  }
}

/// A drag may finish by drop, pointer cancellation or route disposal. The
/// overlay proxy's lifetime covers all three; onReorderEnd does not.
class _ReorderProxyLifetime extends StatefulWidget {
  const _ReorderProxyLifetime({
    required this.animation,
    required this.onRemoved,
    required this.child,
  });
  final Animation<double> animation;
  final VoidCallback onRemoved;
  final Widget child;
  @override
  State<_ReorderProxyLifetime> createState() => _ReorderProxyLifetimeState();
}

class _ReorderProxyLifetimeState extends State<_ReorderProxyLifetime> {
  bool _returned = false;
  bool _advanced = false;
  void _frame() {
    if (widget.animation.value > 0) _advanced = true;
    if (_advanced && widget.animation.value == 0 && !_returned) {
      _returned = true;
      // Move the keyed menu back in this build frame, before the proxy is
      // disposed; a post-frame-only return loses its state for one frame.
      widget.onRemoved();
    }
  }

  @override
  void initState() {
    super.initState();
    widget.animation.addListener(_frame);
  }

  @override
  void didUpdateWidget(_ReorderProxyLifetime oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeListener(_frame);
      widget.animation.addListener(_frame);
    }
  }

  @override
  void dispose() {
    widget.animation.removeListener(_frame);
    final removed = widget.onRemoved;
    if (!_returned) {
      WidgetsBinding.instance.addPostFrameCallback((_) => removed());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The existing row menu is promoted with its card into the local drag overlay.
/// Its GlobalKey keeps state; there is no duplicate control or new optical layer.
class _ReorderMenuScope extends InheritedWidget {
  const _ReorderMenuScope({required super.child});
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ReorderMenuScope>() != null;
  @override
  bool updateShouldNotify(_ReorderMenuScope oldWidget) => false;
}

Future<void> _perform(
  BuildContext context,
  Future<void> Function() operation,
) async {
  try {
    await operation();
  } catch (error) {
    if (context.mounted) {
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

class _ServerGroupDragBoundary extends DragBoundaryDelegate<Rect> {
  _ServerGroupDragBoundary(this.bounds);
  final Rect Function() bounds;
  @override
  bool isWithinBoundary(Rect object) =>
      nearestPositionWithinBoundary(object) == object;
  @override
  Rect nearestPositionWithinBoundary(Rect object) {
    final area = bounds();
    return Rect.fromLTWH(
      object.left.clamp(
        area.left,
        math.max(area.left, area.right - object.width),
      ),
      object.top.clamp(
        area.top,
        math.max(area.top, area.bottom - object.height),
      ),
      object.width,
      object.height,
    );
  }
}
