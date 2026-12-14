import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/native_models.dart';
import '../../core/platform/nirang_native.dart';
import '../../core/localization/app_strings.dart';
import '../../core/widgets/edge_frost.dart';
import '../../core/widgets/glass_dialog.dart';
import '../../core/widgets/glass_surface.dart';
import '../../core/widgets/liquid_controls.dart';
import '../../core/widgets/live_liquid_glass.dart';
import '../vpn/app_controller.dart';
import 'per_app_ordering.dart';

class PerAppProxyScreen extends ConsumerStatefulWidget {
  const PerAppProxyScreen({required this.settings, super.key});

  final NativeSettings settings;

  @override
  ConsumerState<PerAppProxyScreen> createState() => _PerAppProxyScreenState();
}

class _PerAppProxyScreenState extends ConsumerState<PerAppProxyScreen> {
  late String _mode;
  late Set<String> _selected;
  late final Future<List<_InstalledApp>> _apps;
  final _search = TextEditingController();
  String _query = '';
  List<_InstalledApp>? _ordered;
  List<_InstalledApp>? _matches;
  List<_InstalledApp> _visibleApps(List<_InstalledApp> source) {
    final ordered = _ordered ??= orderSelectedFirst(
      source,
      isSelected: (app) => _selected.contains(app.packageName),
      label: (app) => app.name,
    );
    if (_query.isEmpty) return ordered;
    return _matches ??= ordered
        .where((app) => app.searchKey.contains(_query))
        .toList(growable: false);
  }

  void _filter(String value) {
    final query = value.trim().toLowerCase();
    if (query == _query) return;
    setState(() {
      _query = query;
      _matches = null;
    });
  }

  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _mode = widget.settings.perAppMode;
    _selected = widget.settings.perAppPackages.toSet();
    _apps = NirangNative.installedApps().then(
      (items) => items.map(_InstalledApp.fromMap).toList(growable: false),
    );
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _pickMode(String value) {
    if (value == 'help') {
      showNirangDialog<void>(
        context: context,
        builder: (dialog) => NirangAlertDialog(
          title: Text(context.s('perAppModeHelp')),
          content: Text(
            context.s('perAppModeHelpBody'),
            style: const TextStyle(height: 1.75),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(context.s('close')),
            ),
          ],
        ),
      );
    } else {
      setState(() => _mode = value);
    }
  }

  Widget _modeMenu(Map<String, String> labels, bool lite) {
    final actions = [
      for (final entry in labels.entries)
        LiquidActionItem<String>(
          value: entry.key,
          label: entry.value,
          icon: entry.key == _mode
              ? Icons.check_circle_rounded
              : Icons.circle_outlined,
        ),
      LiquidActionItem<String>(
        value: 'help',
        label: context.s('perAppModeHelp'),
        icon: Icons.info_outline_rounded,
      ),
    ];
    final scheme = Theme.of(context).colorScheme;
    final fallback = PopupMenuButton<String>(
      key: lite ? const ValueKey('per-app-mode') : null,
      tooltip: context.s('perAppModeHelp'),
      onSelected: _pickMode,
      position: PopupMenuPosition.under,
      offset: const Offset(0, 6),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      elevation: 5,
      color: scheme.surfaceContainerHigh,
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 290),
      itemBuilder: (_) => [
        for (final action in actions)
          PopupMenuItem<String>(
            value: action.value,
            child: Row(
              children: [
                Icon(
                  action.icon,
                  size: 20,
                  color: action.value == _mode
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    action.label,
                    style: TextStyle(
                      color: action.value == _mode
                          ? scheme.primary
                          : scheme.onSurface,
                      fontWeight: action.value == _mode
                          ? FontWeight.w700
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: scheme.surfaceContainerHigh,
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: .72),
          ),
          boxShadow: [
            BoxShadow(
              color: scheme.shadow.withValues(alpha: .10),
              offset: const Offset(0, 2),
              blurRadius: 5,
            ),
          ],
        ),
        child: Icon(Icons.menu_rounded, size: 22, color: scheme.primary),
      ),
    );
    return SizedBox.square(
      dimension: 44,
      child: lite
          ? fallback
          : LiquidActionMenu<String>(
              key: const ValueKey('per-app-mode'),
              triggerSettings: liquidServerHeaderSettings(
                Theme.of(context).brightness,
                trigger: true,
              ).copyWith(rimShade: .04, rimShadeEnds: 0),
              menuSettings: liquidMessageSettings(Theme.of(context).brightness)
                  .copyWith(
                    // The panel opens over the centre of the app icons. Keep
                    // its rim sampling local to avoid folding in the black gutter.
                    thickness: 32,
                    refractiveIndex: 1.04,
                    rimShade: 0,
                    rimShadeEnds: 0,
                    rimLight: .95,
                  ),
              tooltip: context.s('perAppModeHelp'),
              icon: const Icon(Icons.menu_rounded),
              items: actions,
              onSelected: _pickMode,
              fallback: fallback,
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final labels = {
      'all': context.s('allApps'),
      'selected': context.s('selectedOnly'),
      'exclude': context.s('exclude'),
    };
    final statusBar = MediaQuery.viewPaddingOf(context).top;
    final lite = ref.watch(performanceModeProvider);
    return Scaffold(
      extendBodyBehindAppBar: true,
      extendBody: true,
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        flexibleSpace: const FrostHeader.painted(
          fadeKey: ValueKey('per-app-header-fade'),
        ),
        clipBehavior: Clip.none,
        leadingWidth: 60,
        titleSpacing: 4,
        leading: const Center(child: FrostBackButton()),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.s('perAppProxy'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            Text(
              _mode == 'all'
                  ? labels[_mode]!
                  : '${labels[_mode]} · ${_selected.length}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(
                context,
              ).textTheme.labelMedium?.copyWith(color: scheme.primary),
            ),
          ],
        ),
        actions: [
          _modeMenu(labels, lite),
          TextButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(context.s('apply')),
          ),
        ],
      ),
      bottomNavigationBar: _KeyboardDock(
        child: FrostedSurface(
          radius: 32,
          sigma: 4,
          tintAlpha: Theme.of(context).brightness == Brightness.dark
              ? .64
              : .70,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(32),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: lite ? 0 : .15),
                  Colors.transparent,
                  scheme.primary.withValues(alpha: lite ? 0 : .045),
                ],
              ),
            ),
            child: TextField(
              key: const ValueKey('per-app-search'),
              controller: _search,
              textInputAction: TextInputAction.search,
              onChanged: _filter,
              decoration: InputDecoration(
                filled: false,
                prefixIcon: Icon(
                  Icons.search_rounded,
                  color: scheme.onSurfaceVariant,
                ),
                hintText: context.s('searchApplications'),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: context.s('clear'),
                        icon: const Icon(Icons.cancel_rounded, size: 19),
                        onPressed: () {
                          _search.clear();
                          _filter('');
                        },
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(32),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(32),
                  borderSide: BorderSide(
                    color: scheme.outline.withValues(alpha: .38),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(32),
                  borderSide: BorderSide(color: scheme.primary),
                ),
              ),
            ),
          ),
        ),
      ),
      body: FutureBuilder<List<_InstalledApp>>(
        future: _apps,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(child: Text(context.s('error')));
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final apps = _visibleApps(snapshot.data!);
          final dockHeight = MediaQuery.paddingOf(context).bottom;
          if (apps.isEmpty) {
            return Padding(
              padding: EdgeInsets.only(
                top: statusBar + kToolbarHeight,
                bottom: dockHeight,
              ),
              child: Center(child: Text(context.s('noApplicationsFound'))),
            );
          }
          return ListView.builder(
            itemCount: apps.length,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(
              10,
              statusBar + kToolbarHeight + 14,
              10,
              dockHeight + 12,
            ),
            itemBuilder: (context, index) {
              final app = apps[index];
              final checked = _selected.contains(app.packageName);
              return CheckboxListTile(
                key: ValueKey(app.packageName),
                value: checked,
                enabled: _mode != 'all',
                secondary: app.icon == null
                    ? CircleAvatar(
                        backgroundColor: scheme.primaryContainer,
                        child: Text(app.name.characters.first),
                      )
                    : ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.memory(
                          app.icon!,
                          width: 40,
                          height: 40,
                          cacheWidth: 80,
                          cacheHeight: 80,
                        ),
                      ),
                title: Text(app.name),
                subtitle: Text(
                  app.packageName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onChanged: _mode == 'all'
                    ? null
                    : (value) => setState(() {
                        _ordered = null;
                        _matches = null;
                        if (value == true) {
                          _selected.add(app.packageName);
                        } else {
                          _selected.remove(app.packageName);
                        }
                      }),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _save() async {
    if (_mode == 'selected' && _selected.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.s('selectOneApplication'))),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(appControllerProvider.notifier).updateSettings({
        'perAppMode': _mode,
        'perAppPackages': _selected.toList(growable: false),
      });
      if (mounted) Navigator.pop(context);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

/// Follow the system IME frame by frame. Only interpolate when an Android
/// keyboard reports its final inset in one jump rather than streaming frames.
class _KeyboardDock extends StatefulWidget {
  const _KeyboardDock({required this.child});
  final Widget child;
  @override
  State<_KeyboardDock> createState() => _KeyboardDockState();
}

class _KeyboardDockState extends State<_KeyboardDock> {
  double? _previous;
  Duration _duration = Duration.zero;
  double _bottom = 0;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final safe = MediaQuery.viewPaddingOf(context).bottom;
    final bottom = inset > safe ? inset + 8 : safe + 12;
    if (bottom != _previous) {
      _duration =
          _previous != null &&
              (bottom - _previous!).abs() > 100 &&
              !MediaQuery.disableAnimationsOf(context)
          ? const Duration(milliseconds: 175)
          : Duration.zero;
      _previous = bottom;
      _bottom = bottom;
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedPadding(
    duration: _duration,
    curve: Curves.easeOutCubic,
    padding: EdgeInsets.fromLTRB(16, 6, 16, _bottom),
    child: RepaintBoundary(child: widget.child),
  );
}

class _InstalledApp {
  _InstalledApp(this.packageName, this.name, this.icon);
  late final String searchKey = '$name\n$packageName'.toLowerCase();

  factory _InstalledApp.fromMap(Map<dynamic, dynamic> map) => _InstalledApp(
    '${map['packageName'] ?? ''}',
    '${map['name'] ?? map['packageName'] ?? 'Application'}',
    map['icon'] is Uint8List ? map['icon'] as Uint8List : null,
  );

  final String packageName;
  final String name;
  final Uint8List? icon;
}
