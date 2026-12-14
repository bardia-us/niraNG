import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart' as glass;
import '../../features/vpn/app_controller.dart';
import 'live_liquid_glass.dart';

class FrostHeader extends StatelessWidget {
  const FrostHeader({this.fadeKey, super.key}) : _painted = false;
  const FrostHeader.painted({this.fadeKey, super.key}) : _painted = true;
  final bool _painted;
  final Key? fadeKey;
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: LayoutBuilder(
      builder: (context, box) => OverflowBox(
        alignment: Alignment.topCenter,
        minHeight: box.maxHeight + 24,
        maxHeight: box.maxHeight + 24,
        child: _painted
            ? _PaintedHaze(fadeKey: fadeKey)
            : EdgeFrost(fadeKey: fadeKey),
      ),
    ),
  );
}

/// Paint once above the scrollable content. Only the lower edge fades out.
/// The title has an opaque base even when a bright icon passes underneath.
class _PaintedHaze extends StatelessWidget {
  const _PaintedHaze({this.fadeKey});
  final Key? fadeKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final scheme = theme.colorScheme;
    final base = theme.scaffoldBackgroundColor;
    final mist = Color.lerp(base, scheme.primary, dark ? .075 : .055)!;
    return RepaintBoundary(
      child: DecoratedBox(
        key: fadeKey,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0, .37, .65, .70, .76, .83, .90, .96, 1],
            colors: [
              base,
              Color.lerp(base, mist, .65)!,
              mist,
              mist.withValues(alpha: .98),
              mist.withValues(alpha: .84),
              mist.withValues(alpha: .53),
              mist.withValues(alpha: .20),
              mist.withValues(alpha: .035),
              mist.withValues(alpha: 0),
            ],
          ),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const AlignmentDirectional(-.6, -.36),
              radius: .66,
              colors: [
                Colors.white.withValues(alpha: dark ? .048 : .58),
                Colors.white.withValues(alpha: 0),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Keep the tint above the backdrop filter. A ShaderMask isolates the
/// backdrop in a saveLayer on Impeller and leaves text sharp under the title.
class EdgeFrost extends ConsumerWidget {
  const EdgeFrost({this.bottom = false, this.fadeKey, super.key});
  final Key? fadeKey;
  final bool bottom;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lite = ref.watch(performanceModeProvider);
    final theme = Theme.of(context);
    final color = theme.colorScheme.surface;
    final strength = lite
        ? 1.0
        : theme.brightness == Brightness.dark
        ? .60
        : .66;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!lite)
          glass.ProgressiveBlur(
            // Cap spacing in physical pixels to avoid dotted text on dense screens.
            maxSigma: 4.6 / MediaQuery.devicePixelRatioOf(context),
            falloff: .6,
            direction: bottom
                ? glass.ProgressiveBlurDirection.bottomToTop
                : glass.ProgressiveBlurDirection.topToBottom,
          ),
        DecoratedBox(
          key: fadeKey,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: bottom ? Alignment.bottomCenter : Alignment.topCenter,
              end: bottom ? Alignment.topCenter : Alignment.bottomCenter,
              colors: [
                color.withValues(alpha: strength),
                color.withValues(alpha: lite ? 1 : strength * .95),
                color.withValues(alpha: strength * (lite ? 1 : .72)),
                color.withValues(alpha: strength * .28),
                color.withValues(alpha: 0),
              ],
              stops: const [0, .38, .59, .79, 1],
            ),
          ),
        ),
      ],
    );
  }
}

class FrostBackButton extends ConsumerWidget {
  const FrostBackButton({this.glassKey, super.key});
  final Key? glassKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lite = ref.watch(performanceModeProvider);
    final theme = Theme.of(context);
    final label = MaterialLocalizations.of(context).backButtonTooltip;
    void close() => Navigator.of(context).maybePop();
    return ValueListenableBuilder<bool>(
      valueListenable: liveGlassReadyListenable,
      builder: (context, ready, _) {
        if (lite || !ready) {
          return IconButton.filledTonal(
            tooltip: label,
            onPressed: close,
            icon: const BackButtonIcon(),
          );
        }
        return glass.GlassButton.custom(
          key: glassKey,
          width: 44,
          height: 44,
          onTap: close,
          label: label,
          shape: const glass.LiquidOval(),
          stretch: .32,
          resistance: .012,
          anchorStretch: false,
          interactionScale: 1.08,
          useOwnLayer: true,
          settings: liquidControlSettings(theme.brightness),
          quality: glass.GlassQuality.premium,
          child: IconTheme(
            data: IconThemeData(size: 22, color: theme.colorScheme.onSurface),
            child: const BackButtonIcon(),
          ),
        );
      },
    );
  }
}
