import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

abstract final class AppPalette {
  static const primary = Color(0xFF8E82E8);
  static const lightCanvas = Color(0xFFF8F8FC);
  static const darkCanvas = Color(0xFF10111A);
  static const lightSuccess = Color(0xFF287A62);
  static const darkSuccess = Color(0xFF6FC5AA);
  static const lightWarning = Color(0xFF9A6717);
  static const darkWarning = Color(0xFFE0B465);
}

@immutable
class NirangSemanticColors extends ThemeExtension<NirangSemanticColors> {
  const NirangSemanticColors({required this.success, required this.warning});

  final Color success;
  final Color warning;

  @override
  NirangSemanticColors copyWith({Color? success, Color? warning}) =>
      NirangSemanticColors(
        success: success ?? this.success,
        warning: warning ?? this.warning,
      );

  @override
  NirangSemanticColors lerp(covariant NirangSemanticColors? other, double t) =>
      other == null
      ? this
      : NirangSemanticColors(
          success: Color.lerp(success, other.success, t)!,
          warning: Color.lerp(warning, other.warning, t)!,
        );
}

extension NirangThemeContext on BuildContext {
  NirangSemanticColors get semanticColors =>
      Theme.of(this).extension<NirangSemanticColors>()!;
}

abstract final class AppTheme {
  static const accentColors = <String, Color>{
    'purple': AppPalette.primary,
    'blue': Color(0xFF1976D2),
    'teal': Color(0xFF008B8B),
    'green': Color(0xFF328449),
    'orange': Color(0xFFB96B17),
    'rose': Color(0xFFB94F84),
  };
  static const darkCanvases = <String, Color>{
    'midnight': AppPalette.darkCanvas,
    'graphite': Color(0xFF18191C),
    'oled': Colors.black,
  };
  static final _personalized =
      <(Brightness, bool, String, String), ThemeData>{};

  static ThemeData forSettings({
    required Brightness brightness,
    required bool reducedEffects,
    required String accentColor,
    required String darkCanvas,
  }) {
    final accent = accentColors.containsKey(accentColor)
        ? accentColor
        : 'purple';
    final canvas = darkCanvases.containsKey(darkCanvas)
        ? darkCanvas
        : 'midnight';
    return _personalized.putIfAbsent(
      (brightness, reducedEffects, accent, canvas),
      () => _theme(brightness, reducedEffects, accent: accent, canvas: canvas),
    );
  }

  static final ThemeData light = _theme(Brightness.light, false);
  static final ThemeData dark = _theme(Brightness.dark, false);
  static final ThemeData lightPerformance = _theme(Brightness.light, true);
  static final ThemeData darkPerformance = _theme(Brightness.dark, true);

  static ThemeData _theme(
    Brightness brightness,
    bool reducedEffects, {
    String accent = 'purple',
    String canvas = 'midnight',
  }) {
    final isDark = brightness == Brightness.dark;
    final seedScheme = ColorScheme.fromSeed(
      seedColor: accentColors[accent]!,
      brightness: brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.tonalSpot,
    );
    // Keep Performance opaque and shader-free, but avoid the high container's
    // grey wash over the user's chosen canvas. Foreground/accent stay intact.
    final canvasColor = isDark ? darkCanvases[canvas]! : AppPalette.lightCanvas;
    final scheme = reducedEffects
        ? seedScheme.copyWith(
            surfaceContainerHigh: Color.lerp(
              canvasColor,
              seedScheme.surfaceContainerHigh,
              .72,
            ),
          )
        : seedScheme;
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: canvasColor,
      extensions: [
        NirangSemanticColors(
          success: isDark ? AppPalette.darkSuccess : AppPalette.lightSuccess,
          warning: isDark ? AppPalette.darkWarning : AppPalette.lightWarning,
        ),
      ],
      visualDensity: VisualDensity.compact,
      pageTransitionsTheme: PageTransitionsTheme(
        builders: {
          TargetPlatform.android: reducedEffects
              ? const FadeUpwardsPageTransitionsBuilder()
              : const ZoomPageTransitionsBuilder(
                  allowEnterRouteSnapshotting: true,
                ),
        },
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: .55),
        space: 1,
      ),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        scrolledUnderElevation: 0,
        backgroundColor: scheme.surface.withValues(alpha: .78),
        surfaceTintColor: Colors.transparent,
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
          statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
          systemStatusBarContrastEnforced: false,
        ),
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
      ),
      cardTheme: CardThemeData(
        margin: EdgeInsets.zero,
        elevation: 0,
        color: scheme.surfaceContainerLow.withValues(alpha: isDark ? .76 : .82),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: .45)),
        ),
      ),
      listTileTheme: const ListTileThemeData(
        dense: true,
        minVerticalPadding: 8,
        contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 1),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 74,
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 42),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: .45),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: BorderSide.none,
        ),
      ),
      dialogTheme: DialogThemeData(
        elevation: 0,
        barrierColor: scheme.scrim.withValues(alpha: isDark ? .16 : .07),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        elevation: 0,
        backgroundColor: Colors.transparent,
        modalBackgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        modalBarrierColor: scheme.scrim.withValues(alpha: isDark ? .10 : .08),
        showDragHandle: true,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
    );
  }
}

abstract final class NirangVisualEffects {
  static BoxDecoration shellBackground(
    ThemeData theme, {
    required bool reducedEffects,
  }) {
    final background = theme.scaffoldBackgroundColor;
    if (reducedEffects ||
        (theme.brightness == Brightness.dark && background == Colors.black)) {
      return BoxDecoration(color: background);
    }

    final scheme = theme.colorScheme;
    if (theme.brightness == Brightness.dark) {
      return BoxDecoration(
        // Optical capture owns this decoration, but not the Scaffold below it.
        // Flatten each glow onto the selected canvas before sampling it.
        color: background,
        gradient: RadialGradient(
          center: const Alignment(.72, -.82),
          radius: 1.45,
          colors: [
            Color.alphaBlend(scheme.primary.withValues(alpha: .14), background),
            Color.alphaBlend(
              scheme.secondary.withValues(alpha: .055),
              background,
            ),
            background,
          ],
          stops: const [0, .38, 1],
        ),
      );
    }

    // Keep every light-mode gradient stop opaque. Transparent gradient stops
    // can be composited as black by some Android GPU drivers when combined
    // with a backdrop filter.
    final primaryGlow = Color.alphaBlend(
      scheme.primary.withValues(alpha: .17),
      background,
    );
    final secondaryGlow = Color.alphaBlend(
      scheme.secondary.withValues(alpha: .065),
      background,
    );
    return BoxDecoration(
      color: background,
      gradient: RadialGradient(
        center: const Alignment(.78, -.94),
        radius: 1.36,
        colors: [primaryGlow, secondaryGlow, background],
        stops: const [0, .34, 1],
      ),
    );
  }

  static double chromeBlur(ThemeData theme, double darkValue) =>
      theme.brightness == Brightness.dark ? darkValue : 6;

  static Color chromeColor(
    ThemeData theme, {
    required bool reducedEffects,
    required double darkAlpha,
  }) {
    final alpha = reducedEffects
        ? .96
        : theme.brightness == Brightness.dark
        ? darkAlpha
        : .88;
    return theme.colorScheme.surface.withValues(alpha: alpha);
  }
}

/// Use the warning colour only for measured results. Failed probes use the
/// existing error presentation and have no numeric latency.
Color? slowPingColor(BuildContext context, int? milliseconds) =>
    milliseconds != null && milliseconds > 250
    ? context.semanticColors.warning
    : null;
