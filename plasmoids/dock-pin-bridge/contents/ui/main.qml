import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

PlasmoidItem {
    id: bridgeRoot

    readonly property bool inEditMode: Boolean(
        Plasmoid.containment
        && Plasmoid.containment.corona
        && Plasmoid.containment.corona.editMode === true
    )
    readonly property bool supportsLaunchers: findDockApplet() !== null

    Plasmoid.status: PlasmaCore.Types.HiddenStatus
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    preferredRepresentation: fullRepresentation

    function findDockApplet() {
        const cont = Plasmoid.containment;
        if (!cont || !cont.applets) {
            return null;
        }
        const list = cont.applets;
        for (let i = 0; i < list.length; ++i) {
            const a = list[i];
            if (a && a.metaData && String(a.metaData.pluginId) === "com.macosglass.dock") {
                return a;
            }
        }
        return null;
    }

    function findContainmentItem() {
        let cur = bridgeRoot.parent;
        while (cur) {
            if (typeof cur.itemFor === "function") {
                return cur;
            }
            cur = cur.parent;
        }
        return null;
    }

    function findDockItem() {
        const dockApplet = findDockApplet();
        const contItem = findContainmentItem();
        if (!dockApplet || !contItem) {
            return null;
        }
        return contItem.itemFor(dockApplet);
    }

    function normalizeToLauncherUrl(rawUrl) {
        let str = String(rawUrl || "").trim();
        if (str.length === 0) {
            return "";
        }
        const qIdx = str.indexOf("?");
        if (qIdx !== -1) {
            str = str.slice(0, qIdx);
        }
        if (str.length === 0) {
            return "";
        }
        if (str.indexOf("applications:") === 0) {
            return str;
        }

        const wasFileUrl = str.indexOf("file://") === 0;
        let path = str;
        if (wasFileUrl) {
            path = str.slice("file://".length);
            try {
                path = decodeURIComponent(path);
            } catch (e) {}
        }

        const appsMarker = "/applications/";
        const markerIdx = path.indexOf(appsMarker);
        if (markerIdx !== -1 && path.endsWith(".desktop")) {
            const rel = path.slice(markerIdx + appsMarker.length);
            if (rel.length > 0) {
                return "applications:" + rel.replace(/\//g, "-");
            }
        }

        if (path.endsWith(".desktop")) {
            if (wasFileUrl) {
                return str;
            }
            if (str.charAt(0) === "/") {
                return "file://" + str;
            }
            return "applications:" + str;
        }

        return "";
    }

    function readConfiguredLaunchers(dockApplet) {
        const out = [];
        if (!dockApplet || !dockApplet.configuration) {
            return out;
        }
        const raw = dockApplet.configuration.launchers;
        if (!raw || raw.length === undefined) {
            return out;
        }
        for (let i = 0; i < raw.length; ++i) {
            const norm = normalizeToLauncherUrl(raw[i]);
            if (norm.length > 0 && out.indexOf(norm) === -1) {
                out.push(norm);
            }
        }
        return out;
    }

    function hasLauncher(url: url): bool {
        const dockItem = findDockItem();
        if (dockItem && typeof dockItem.hasLauncher === "function") {
            return dockItem.hasLauncher(url) === true;
        }
        const dockApplet = findDockApplet();
        if (!dockApplet) {
            return false;
        }
        const norm = normalizeToLauncherUrl(url);
        if (norm.length === 0) {
            return false;
        }
        const list = readConfiguredLaunchers(dockApplet);
        return list.indexOf(norm) !== -1;
    }

    function addLauncher(url: url): void {
        if (Plasmoid.immutability === PlasmaCore.Types.SystemImmutable) {
            return;
        }
        const dockItem = findDockItem();
        if (dockItem && typeof dockItem.addLauncher === "function") {
            dockItem.addLauncher(url);
            return;
        }
        const dockApplet = findDockApplet();
        if (!dockApplet || !dockApplet.configuration) {
            return;
        }
        const norm = normalizeToLauncherUrl(url);
        if (norm.length === 0) {
            return;
        }
        const list = readConfiguredLaunchers(dockApplet);
        if (list.indexOf(norm) === -1) {
            list.push(norm);
            dockApplet.configuration.launchers = list;
        }
    }

    function removeLauncher(url: url): void {
        if (Plasmoid.immutability === PlasmaCore.Types.SystemImmutable) {
            return;
        }
        const dockItem = findDockItem();
        if (dockItem && typeof dockItem.removeLauncher === "function") {
            dockItem.removeLauncher(url);
            return;
        }
        const dockApplet = findDockApplet();
        if (!dockApplet || !dockApplet.configuration) {
            return;
        }
        const norm = normalizeToLauncherUrl(url);
        if (norm.length === 0) {
            return;
        }
        const list = readConfiguredLaunchers(dockApplet);
        const filtered = list.filter(function(item) {
            return item !== norm;
        });
        if (filtered.length !== list.length) {
            dockApplet.configuration.launchers = filtered;
        }
    }

    fullRepresentation: Item {
        implicitWidth: bridgeRoot.inEditMode ? 24 : 0
        implicitHeight: bridgeRoot.inEditMode ? 24 : 0
        Layout.preferredWidth: implicitWidth
        Layout.preferredHeight: implicitHeight
        Layout.minimumWidth: implicitWidth
        Layout.minimumHeight: implicitHeight
        Layout.maximumWidth: implicitWidth
        Layout.maximumHeight: implicitHeight

        Kirigami.Icon {
            visible: bridgeRoot.inEditMode
            anchors.centerIn: parent
            width: 16
            height: 16
            source: "window-pin-symbolic"
        }
    }
}

