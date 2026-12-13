pragma Singleton
import QtQuick

QtObject {
    id: tokens

    readonly property SystemPalette palette: SystemPalette {
        colorGroup: SystemPalette.Active
    }

    readonly property bool isDark: (0.299 * palette.window.r
                                    + 0.587 * palette.window.g
                                    + 0.114 * palette.window.b) < 0.5

    // Typography & Semantic Colors
    readonly property color textPrimary: palette.windowText
    readonly property color textSecondary: isDark
        ? Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, 0.80)
        : Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, 0.78)
    readonly property color textMuted: isDark
        ? Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, 0.56)
        : Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, 0.54)

    readonly property color accentColor: palette.highlight
    readonly property color destructiveColor: isDark ? "#ff5f57" : "#d92d20"
    readonly property color warningColor: isDark ? "#ffb84d" : "#b54708"
    readonly property color warningFill: isDark
        ? Qt.rgba(1.0, 0.72, 0.30, 0.16)
        : Qt.rgba(0.95, 0.62, 0.12, 0.14)
    readonly property color warningBorder: isDark
        ? Qt.rgba(1.0, 0.76, 0.36, 0.36)
        : Qt.rgba(0.76, 0.42, 0.04, 0.28)

    // Geometry & Spacing Metrics
    readonly property real radiusMenu: 14
    readonly property real radiusItem: 8
    readonly property real radiusPill: 999
    readonly property int paddingMenu: 6
    readonly property int spacingCompact: 2

    // Motion Tokens (ms)
    readonly property int animFast: 110
    readonly property int animNormal: 180
    readonly property int animSpring: 220

    function clampIntensity(intensity) {
        if (intensity === undefined || intensity === null) {
            return 1;
        }
        return Math.max(0, Math.min(2, Math.round(intensity)));
    }

    function clampOpacity(alpha, fallback) {
        if (alpha === undefined || alpha === null || isNaN(alpha) || alpha < 0) {
            return fallback;
        }
        return Math.max(0.0, Math.min(1.0, alpha));
    }

    // 0 = Auto (Follow Theme), 1 = Clear Neutral, 2 = Dark Smoked, 3 = Light Frosted
    function clampTintMode(tintMode) {
        if (tintMode === undefined || tintMode === null) {
            return 0;
        }
        return Math.max(0, Math.min(3, Math.round(tintMode)));
    }

    function resolveGlassRgb(tintMode) {
        const mode = clampTintMode(tintMode);
        if (mode === 1) {
            return { r: 0.45, g: 0.48, b: 0.56, alphaScale: 0.55 };
        }
        if (mode === 2) {
            return { r: 0.07, g: 0.08, b: 0.12, alphaScale: 1.0 };
        }
        if (mode === 3) {
            return { r: 0.96, g: 0.97, b: 1.0, alphaScale: 1.0 };
        }
        // Auto: dark smoked in dark theme, ultra-sheer cool frost in light theme
        if (isDark) {
            return { r: 0.07, g: 0.08, b: 0.12, alphaScale: 1.0 };
        }
        return { r: 0.95, g: 0.97, b: 1.0, alphaScale: 0.78 };
    }

    // CSS-opacity-like translucent fill for docked/floating top bar
    function panelSurfaceFill(intensity, opacityOverride, tintMode) {
        const lvl = clampIntensity(intensity);
        const defaultAlphas = [0.30, 0.18, 0.10];
        const baseAlpha = clampOpacity(opacityOverride, defaultAlphas[lvl]);
        const rgb = resolveGlassRgb(tintMode);
        return Qt.rgba(rgb.r, rgb.g, rgb.b, Math.min(1.0, baseAlpha * rgb.alphaScale));
    }

    // CSS-opacity-like translucent fill for dropdown menus and popups
    function surfaceFill(intensity, opacityOverride, tintMode) {
        const lvl = clampIntensity(intensity);
        const defaultAlphas = [0.48, 0.34, 0.22];
        const baseAlpha = clampOpacity(opacityOverride, defaultAlphas[lvl]);
        const rgb = resolveGlassRgb(tintMode);
        return Qt.rgba(rgb.r, rgb.g, rgb.b, Math.min(1.0, baseAlpha * rgb.alphaScale));
    }

    function surfaceTopGradient(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.06, 0.10, 0.15];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.12, 0.18, 0.24];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function surfaceBottomGradient(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.02, 0.03, 0.05];
            return Qt.rgba(0.0, 0.0, 0.0, alphas[lvl]);
        }
        const alphas = [0.03, 0.05, 0.08];
        return Qt.rgba(0.75, 0.80, 0.90, alphas[lvl]);
    }

    function specularTopColor(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.22, 0.32, 0.44];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.48, 0.62, 0.76];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function specularBottomColor(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.06, 0.10, 0.16];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.16, 0.24, 0.34];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function outerBorderColor(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.14, 0.18, 0.24];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.10, 0.14, 0.19];
        return Qt.rgba(0.05, 0.08, 0.14, alphas[lvl]);
    }

    function dividerColor(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.12, 0.15, 0.19];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.09, 0.12, 0.16];
        return Qt.rgba(0.04, 0.07, 0.12, alphas[lvl]);
    }

    function pillHoverFill(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.12, 0.16, 0.22];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.18, 0.26, 0.36];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function pillActiveFill(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.20, 0.26, 0.34];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.30, 0.42, 0.54];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function menuItemHoverFill(intensity) {
        const lvl = clampIntensity(intensity);
        const a = accentColor;
        const baseAlpha = isDark ? [0.26, 0.34, 0.42][lvl] : [0.18, 0.24, 0.30][lvl];
        return Qt.rgba(a.r, a.g, a.b, baseAlpha);
    }

    function destructiveHoverFill() {
        return isDark ? Qt.rgba(1.0, 0.37, 0.34, 0.22) : Qt.rgba(0.85, 0.18, 0.13, 0.14);
    }

    function sheenColor(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.06, 0.10, 0.16];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.14, 0.20, 0.28];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    // macOS 26 Tahoe Floating Pill / Circle / Tile Tokens
    function tahoeTileFill(intensity, opacityOverride, tintMode) {
        const lvl = clampIntensity(intensity);
        const defaultAlphas = [0.38, 0.30, 0.22];
        const baseAlpha = clampOpacity(opacityOverride, defaultAlphas[lvl]);
        const rgb = resolveGlassRgb(tintMode);
        return Qt.rgba(rgb.r, rgb.g, rgb.b, Math.min(1.0, baseAlpha * rgb.alphaScale));
    }

    function tahoeBlueTop(intensity) {
        const lvl = clampIntensity(intensity);
        const alphas = [0.76, 0.84, 0.92];
        return Qt.rgba(0.18, 0.60, 1.0, alphas[lvl]);
    }

    function tahoeBlueBottom(intensity) {
        const lvl = clampIntensity(intensity);
        const alphas = [0.68, 0.78, 0.88];
        return Qt.rgba(0.04, 0.48, 1.0, alphas[lvl]);
    }

    function tahoeBlueBorder(intensity) {
        const lvl = clampIntensity(intensity);
        const alphas = [0.46, 0.62, 0.78];
        return Qt.rgba(0.66, 0.86, 1.0, alphas[lvl]);
    }

    function tahoePillBorder(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.18, 0.26, 0.34];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.36, 0.48, 0.62];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function privacyColor(category) {
        const c = String(category || "").toLowerCase();
        if (c === "camera") {
            return "#30D158";
        }
        if (c === "microphone") {
            return "#FF9F0A";
        }
        if (c === "screen" || c === "audio_capture") {
            return "#BF5AF2";
        }
        if (c === "location" || c === "inhibition" || c === "nightlight" || c === "service") {
            return "#0A84FF";
        }
        return "transparent";
    }
}
