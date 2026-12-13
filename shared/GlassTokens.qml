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
        ? Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, 0.78)
        : Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, 0.76)
    readonly property color textMuted: isDark
        ? Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, 0.54)
        : Qt.rgba(palette.windowText.r, palette.windowText.g, palette.windowText.b, 0.52)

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

    // 0 = Subtle (high legibility), 1 = Balanced (default), 2 = Vivid (deep translucent glass)
    function surfaceFill(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.78, 0.62, 0.46];
            return Qt.rgba(0.11, 0.12, 0.16, alphas[lvl]);
        }
        const alphas = [0.84, 0.70, 0.54];
        return Qt.rgba(0.96, 0.97, 1.0, alphas[lvl]);
    }

    function surfaceTopGradient(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.10, 0.15, 0.22];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.42, 0.54, 0.66];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function surfaceBottomGradient(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.02, 0.03, 0.05];
            return Qt.rgba(0.0, 0.0, 0.0, alphas[lvl]);
        }
        const alphas = [0.04, 0.07, 0.11];
        return Qt.rgba(0.75, 0.80, 0.90, alphas[lvl]);
    }

    function specularTopColor(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.22, 0.34, 0.48];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.72, 0.86, 0.95];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function specularBottomColor(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.08, 0.13, 0.20];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.22, 0.32, 0.44];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function outerBorderColor(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.14, 0.18, 0.24];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.10, 0.13, 0.17];
        return Qt.rgba(0.05, 0.08, 0.14, alphas[lvl]);
    }

    function dividerColor(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.12, 0.15, 0.19];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.09, 0.12, 0.15];
        return Qt.rgba(0.04, 0.07, 0.12, alphas[lvl]);
    }

    function pillHoverFill(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.12, 0.16, 0.22];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.18, 0.28, 0.38];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }

    function pillActiveFill(intensity) {
        const lvl = clampIntensity(intensity);
        if (isDark) {
            const alphas = [0.20, 0.26, 0.34];
            return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
        }
        const alphas = [0.34, 0.46, 0.58];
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
        const alphas = [0.16, 0.24, 0.34];
        return Qt.rgba(1.0, 1.0, 1.0, alphas[lvl]);
    }
}

