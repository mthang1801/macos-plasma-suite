import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import "shared" as Glass

Glass.GlassSurface {
    id: wcCard

    property string zonesConfig: "Ho Chi Minh=Asia/Ho_Chi_Minh,Tokyo=Asia/Tokyo,London=Europe/London,New York=America/New_York"
    property var zoneOffsets: ({})
    property bool use24Hour: false
    property var nowDate: new Date()
    property int glassIntensity: 1

    readonly property var parsedZones: {
        const raw = String(zonesConfig || "").trim();
        if (raw.length === 0) {
            return [];
        }
        const parts = raw.split(",");
        const out = [];
        for (let i = 0; i < parts.length && out.length < 4; ++i) {
            const token = parts[i].trim();
            if (token.length === 0) continue;
            const eq = token.indexOf("=");
            if (eq > 0 && eq < token.length - 1) {
                out.push({
                    label: token.slice(0, eq).trim(),
                    zone: token.slice(eq + 1).trim()
                });
            } else {
                const segs = token.split("/");
                const city = segs[segs.length - 1].replace(/_/g, " ");
                out.push({
                    label: city,
                    zone: token
                });
            }
        }
        return out;
    }

    function resolveOffsetMinutes(zoneId) {
        if (zoneOffsets && zoneOffsets[zoneId] !== undefined && isFinite(Number(zoneOffsets[zoneId]))) {
            return Number(zoneOffsets[zoneId]);
        }
        // Fallback try Intl in case running with full ICU
        try {
            const dt = nowDate || new Date();
            const fmtParts = new Intl.DateTimeFormat("en-CA", {
                timeZone: zoneId,
                year: "numeric",
                month: "2-digit",
                day: "2-digit",
                hour: "2-digit",
                minute: "2-digit",
                hourCycle: "h23"
            }).formatToParts(dt);
            const map = {};
            for (let i = 0; i < fmtParts.length; ++i) {
                map[fmtParts[i].type] = Number(fmtParts[i].value);
            }
            const zoneAsUtc = Date.UTC(map.year, map.month - 1, map.day, map.hour, map.minute);
            return Math.round((zoneAsUtc - dt.getTime()) / 60000);
        } catch (e) {
            return null;
        }
    }

    function formatZoneTime(dt, zoneId, is24, offsetsRef) {
        void offsetsRef;
        const offMin = resolveOffsetMinutes(zoneId);
        if (offMin === null || !dt || typeof dt.getTime !== "function") {
            return "--:--";
        }
        const wall = new Date(dt.getTime() + (offMin * 60000));
        const rawH = wall.getUTCHours();
        const mm = String(wall.getUTCMinutes()).padStart(2, "0");
        if (is24) {
            return String(rawH).padStart(2, "0") + ":" + mm;
        }
        const ampm = rawH >= 12 ? "PM" : "AM";
        const h12 = (rawH % 12 === 0) ? 12 : (rawH % 12);
        return String(h12) + ":" + mm + " " + ampm;
    }

    function formatZoneOffset(dt, zoneId, offsetsRef) {
        void offsetsRef;
        const offMin = resolveOffsetMinutes(zoneId);
        if (offMin === null || !dt || typeof dt.getTime !== "function") {
            return i18n("Loading…");
        }
        const localYmd = (dt.getFullYear() * 10000) + ((dt.getMonth() + 1) * 100) + dt.getDate();
        const wall = new Date(dt.getTime() + (offMin * 60000));
        const zoneYmd = (wall.getUTCFullYear() * 10000) + ((wall.getUTCMonth() + 1) * 100) + wall.getUTCDate();
        const dayTag = zoneYmd > localYmd
            ? i18n("Tomorrow")
            : (zoneYmd < localYmd ? i18n("Yesterday") : i18n("Today"));
        const localOffsetMin = -dt.getTimezoneOffset();
        const diffHrs = Math.round((offMin - localOffsetMin) / 60);
        const sign = diffHrs >= 0 ? "+" : "";
        return dayTag + " · " + sign + String(diffHrs) + "h";
    }

    intensity: glassIntensity
    fillOpacity: Glass.GlassTokens.isDark ? 0.24 : 0.34
    radius: 18
    enablePointerSheen: false

    implicitHeight: Math.round(col.implicitHeight + 22)

    ColumnLayout {
        id: col
        anchors.fill: parent
        anchors.margins: 11
        spacing: 8

        Label {
            Layout.fillWidth: true
            text: i18n("World Clock")
            font.pixelSize: 12
            font.weight: Font.DemiBold
            color: Glass.GlassTokens.textPrimary
        }

        GridLayout {
            Layout.fillWidth: true
            columns: 2
            rowSpacing: 7
            columnSpacing: 7

            Repeater {
                model: wcCard.parsedZones

                Rectangle {
                    id: cityTile
                    required property var modelData

                    Layout.fillWidth: true
                    implicitHeight: 54
                    radius: 12
                    color: Glass.GlassTokens.isDark
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.06)
                        : Qt.rgba(0.05, 0.08, 0.14, 0.05)
                    border.width: 1
                    border.color: Glass.GlassTokens.outerBorderColor(wcCard.glassIntensity)

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 8
                        spacing: 1

                        Label {
                            Layout.fillWidth: true
                            text: cityTile.modelData.label
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textPrimary
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: wcCard.formatZoneOffset(wcCard.nowDate, cityTile.modelData.zone, wcCard.zoneOffsets)
                            font.pixelSize: 10
                            color: Glass.GlassTokens.textMuted
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: wcCard.formatZoneTime(wcCard.nowDate, cityTile.modelData.zone, wcCard.use24Hour, wcCard.zoneOffsets)
                            font.pixelSize: 14
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textPrimary
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }
}
