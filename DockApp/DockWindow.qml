import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import qs.DockApp

// Application dock: the running applications plus a persistent list of pinned
// ones, on a single (primary) screen at the bottom edge.
//
// It runs on any compositor with wlr-layer-shell and
// wlr-foreign-toplevel-management (Hyprland, niri, Sway, ...). The Hyprland
// integrations — primary monitor lookup and the focus grab that closes the
// context menu — are only used while Hyprland is running; elsewhere the dock
// falls back to compositor-neutral behaviour.
PanelWindow {
    id: root

    // Hyprland sets this for every process it starts. Checked before anything
    // touches the Hyprland singleton, which would otherwise try (and warn
    // about failing) to reach Hyprland's IPC socket on other compositors.
    // Unset comes back as null/undefined, both falsy, as is an empty value.
    readonly property bool isHyprland:
        !!Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")

    // --- WAYLAND CONFIGURATION ---
    WlrLayershell.layer: WlrLayer.Top
    // The dock claims its strip of the screen so windows tile above it instead
    // of running underneath. Only the pill itself is reserved (the window is
    // taller to leave room for the shadow), see exclusiveZone below.
    //
    // Autohiding and reserving space are mutually exclusive — a hidden dock that
    // still holds a gap open would be pointless — so an autohiding dock (or one
    // with dock.reserveSpace turned off) goes back to floating over the windows.
    exclusionMode: root.reservesSpace
        ? ExclusionMode.Normal
        : ExclusionMode.Ignore

    // Shown on one screen only:
    //   1. dock.screen, an output name ("DP-1", "eDP-1"), when it is set and
    //      that output is connected;
    //   2. on Hyprland, the monitor with id 0;
    //   3. otherwise the first screen Quickshell knows.
    screen: {
        const screens = Quickshell.screens
        if (!screens || screens.length === 0)
            return null
        const wanted = `${root.settings.dock.screen ?? ""}`.trim()
        if (wanted !== "") {
            for (let s = 0; s < screens.length; s++)
                if (screens[s].name === wanted)
                    return screens[s]
        }
        if (root.isHyprland) {
            const monitors = Hyprland.monitors.values
            for (let i = 0; i < monitors.length; i++) {
                if (monitors[i].id !== 0)
                    continue
                for (let s = 0; s < screens.length; s++)
                    if (screens[s].name === monitors[i].name)
                        return screens[s]
            }
        }
        return screens[0]
    }

    // --- USER SETTINGS ---
    // Read and written by the DockSettings singleton, which owns the settings
    // files. It lives outside this window because dock.enabled decides whether
    // the window is created at all (see DockLoader).
    readonly property var settings: DockSettings.settings

    // --- PINNING ---
    readonly property var pinnedApps: settings.apps.pinned

    // Compared on resolved keys, not on the raw strings: a stored id may be an
    // executable name ("claude-desktop") while the key is the desktop entry id
    // it resolves to (com.anthropic.Claude).
    function isPinned(key: string): bool {
        const pinned = root.pinnedApps
        for (let i = 0; i < pinned.length; i++)
            if (root.entryKey(pinned[i]) === key)
                return true
        return false
    }

    // Append an app to the pinned list (it keeps its position from then on).
    function pinApp(key: string): void {
        if (!key || root.isPinned(key))
            return
        DockSettings.persistPinned(root.pinnedApps.concat([key]))
    }

    function unpinApp(key: string): void {
        if (!key)
            return
        DockSettings.persistPinned(
            root.pinnedApps.filter(id => root.entryKey(id) !== key))
    }

    // Move the pinned app at position `from` to position `to` (both indices
    // into the pinned part of dockEntries). The stored list is rewritten
    // without duplicates — dockEntries already ignores them, so its indices
    // only line up with the de-duplicated list.
    function movePinned(from: int, to: int): void {
        if (from === to || from < 0 || to < 0)
            return
        let seen = ({})
        let list = []
        const pinned = root.pinnedApps
        for (let i = 0; i < pinned.length; i++) {
            const key = root.entryKey(pinned[i])
            if (key === "" || seen[key])
                continue
            seen[key] = true
            list.push(pinned[i])
        }
        if (from >= list.length || to >= list.length)
            return
        const moved = list.splice(from, 1)[0]
        list.splice(to, 0, moved)
        DockSettings.persistPinned(list)
    }

    // --- REORDERING (drag and drop) ---
    // A pinned icon dragged sideways moves within the pinned group. The model
    // is left alone during the drag — a Repeater rebuilds every delegate when
    // its array model changes, which would drop the drag mid-gesture — and the
    // icons between the old and the new position slide aside instead (see
    // DockItem.shift). The new order is written on release.
    property int dragFrom: -1
    property int dragTo: -1
    readonly property bool dragging: dragFrom >= 0
    // Distance between the centres of two neighbouring icons.
    readonly property real slotWidth: settings.dock.iconSize + 16
        + settings.dock.spacing
    readonly property int pinnedCount: {
        let n = 0
        const entries = root.dockEntries
        for (let i = 0; i < entries.length; i++)
            if (entries[i].pinned)
                n++
        return n
    }

    function beginDrag(index: int): void {
        root.closeMenu()
        root.dragFrom = index
        root.dragTo = index
    }

    function finishDrag(): void {
        const from = root.dragFrom
        const to = root.dragTo
        root.dragFrom = -1
        root.dragTo = -1
        root.movePinned(from, to)
    }

    function cancelDrag(): void {
        root.dragFrom = -1
        root.dragTo = -1
    }

    // --- APP MODEL ---
    // The desktop entry for a window's app id or a pinned id, or null.
    function lookupEntry(appId: string): var {
        if (!appId)
            return null
        const direct = DesktopEntries.heuristicLookup(appId)
        if (direct)
            return direct
        // Pinned ids inherited from nwg-dock are executable names
        // ("claude-desktop"), which heuristicLookup does not match against an
        // entry named differently (com.anthropic.Claude). Fall back to the first
        // entry whose command runs that executable.
        const wanted = appId.toLowerCase()
        const apps = DesktopEntries.applications.values
        for (let i = 0; i < apps.length; i++) {
            const command = apps[i].command
            if (!command || command.length === 0)
                continue
            if (`${command[0]}`.split("/").pop().toLowerCase() === wanted)
                return apps[i]
        }
        return null
    }

    // Group key shared by windows and pinned entries: the desktop entry id when
    // one can be found for the window's app id (so "org.mozilla.firefox",
    // "firefox" and the pinned "firefox" all land in the same slot), otherwise
    // the lowercased app id.
    function entryKey(appId: string): string {
        if (!appId)
            return ""
        const entry = root.lookupEntry(appId)
        return entry ? entry.id : appId.toLowerCase()
    }

    // Icon file for an app: the desktop entry's icon when there is one,
    // otherwise the app id itself as an icon-theme name — which is how apps
    // without an installed desktop entry (e.g. a pinned "obsidian") still get
    // their themed icon. The provider prefix and query string a desktop entry
    // may carry are stripped, the same way the overview does it.
    function iconFor(entry: var, appId: string): string {
        const raw = `${entry?.icon ?? ""}`.trim()
            .replace(/^image:\/\/icon\//, "").split("?")[0].trim()
        const name = raw.length > 0 ? raw : (appId ? appId : "")
        return Quickshell.iconPath(
            name.length > 0 ? name : "application-x-executable",
            "application-x-executable")
    }

    // The dock's items: the pinned apps first, in their stored order, followed
    // by the running apps that are not pinned. Each item groups all windows of
    // one app and carries everything the delegate needs to draw it:
    //   { key, appId, desktopEntry, name, iconSource, windows: [Toplevel], pinned }
    readonly property var dockEntries: {
        DesktopEntries.applications.values   // re-run when the entry index updates
        const toplevels = ToplevelManager.toplevels.values
        let byKey = ({})
        let order = []

        function makeItem(key, appId, pinned) {
            const desktopEntry = root.lookupEntry(appId)
            const name = desktopEntry && desktopEntry.name.length > 0
                ? desktopEntry.name : appId
            return { "key": key, "appId": appId, "desktopEntry": desktopEntry,
                     "name": name, "iconSource": root.iconFor(desktopEntry, appId),
                     "windows": [], "pinned": pinned }
        }

        const pinned = root.pinnedApps
        for (let i = 0; i < pinned.length; i++) {
            const key = root.entryKey(pinned[i])
            if (key === "" || byKey[key] !== undefined)
                continue
            byKey[key] = makeItem(key, pinned[i], true)
            order.push(key)
        }

        for (let i = 0; i < toplevels.length; i++) {
            const toplevel = toplevels[i]
            const key = root.entryKey(toplevel.appId)
            if (key === "")
                continue
            if (byKey[key] === undefined) {
                byKey[key] = makeItem(key, toplevel.appId, false)
                order.push(key)
            }
            byKey[key].windows.push(toplevel)
        }

        return order.map(key => byKey[key])
    }

    // --- VISIBILITY ---
    // This window exists only while the dock is enabled — DockLoader creates and
    // destroys it with the flag — so there is nothing to hide here.
    property bool autohide: settings.dock.autohide

    // Whether the dock holds a gap open at the bottom of the screen.
    readonly property bool reservesSpace: settings.dock.reserveSpace && !autohide
    // The pill plus its bottom margin — not the full window height, which also
    // covers the drop shadow and the slide-out distance.
    exclusiveZone: reservesSpace ? dockHeight + settings.dock.marginBottom : 0

    // --- CONTEXT MENU ---
    // One menu for the whole dock, drawn inside this window above the item it
    // was opened from. Only one can be open, so right-clicking another icon just
    // moves it.
    property var menuItem: null
    readonly property bool menuOpen: contextMenu.visible

    function openMenuFor(item, actions): void {
        root.menuItem = item
        contextMenu.actions = actions
        contextMenu.visible = true
    }

    function closeMenu(): void {
        contextMenu.visible = false
        root.menuItem = null
    }

    // Dismiss the menu when the pointer or keyboard goes to another window. The
    // grab is held on this window (a layer surface), so clicks on the dock and
    // on the menu itself still arrive normally. The protocol behind it is
    // Hyprland's own, so it is only used there.
    HyprlandFocusGrab {
        windows: [root]
        active: root.isHyprland && contextMenu.visible
        onCleared: root.closeMenu()
    }

    // Elsewhere a click in another window never reaches the dock, so the menu
    // closes once the pointer has left the dock window (which, while the menu
    // is open, covers the menu as well) for menuCloseDelay ms. Coming back in
    // time keeps it open.
    Timer {
        id: menuCloseDelay
        interval: 800
        onTriggered: root.closeMenu()
    }

    // Slid into view when autohide is off, while the pointer is on the dock (or
    // in the hot zone at the screen edge), and while a context menu is open.
    readonly property bool revealed: !autohide || root.pointerHeld
        || root.menuOpen

    // The pointer's hover, held for dock.hideDelay ms after it leaves. Without
    // the grace period the dock snaps shut on every momentary gap in the hover:
    // crossing from the hot zone up to the still-sliding pill, slipping between
    // the pill and the screen edge, or brushing past the edge of the pill.
    property bool pointerHeld: false

    Timer {
        id: hideDelay
        interval: root.settings.dock.hideDelay
        onTriggered: root.pointerHeld = false
    }

    color: "transparent"

    anchors {
        bottom: true
        left: true
        right: true
    }

    // Height of the visible pill, and of the window around it. The window is
    // taller than the pill to leave room for the drop shadow and for the pill to
    // slide down out of view when autohiding.
    readonly property int dockHeight: settings.dock.iconSize
        + 2 * settings.pill.padding + 10
    // Room above the pill for the context menu, which is drawn inside this
    // window. It is reserved permanently rather than added when a menu opens:
    // resizing the layer surface on open/close makes the whole dock flicker.
    // The area stays transparent and click-through (see mask), and the reserved
    // space (exclusiveZone) is set explicitly, so the extra height costs
    // nothing. Sized for the tallest menu: four 36px rows (a pinned, running
    // app with the launcher button hidden: Unpin, New Window, Close, Dock
    // Settings), 2px apart, in a box with 8px padding, plus the 8px gap above
    // the pill.
    readonly property int menuReserve: 4 * 36 + 3 * 2 + 16 + 8
    implicitHeight: dockHeight + settings.dock.marginBottom + 30 + menuReserve

    // Only the pill takes pointer input; the transparent rest of the window
    // stays click-through so it never swallows clicks meant for the windows
    // behind it. While a menu is open the whole window takes input, so the menu
    // entries are clickable and a click on the dock's empty area dismisses the
    // menu.
    //
    // While autohiding, a full-width strip at the screen edge stays active on
    // top of the pill: hidden it is the hot zone that reveals the dock, revealed
    // it bridges the marginBottom gap below the pill. The strip has to keep
    // taking input after the reveal, or the pointer that triggered it — still at
    // the very bottom of the screen, and possibly nowhere near the pill
    // horizontally — would land outside the input region and hide the dock right
    // back again.
    readonly property int hotZoneHeight: root.revealed
        ? settings.dock.marginBottom + 3
        : 3

    mask: Region {
        Region {
            x: 0
            y: 0
            width: root.menuOpen ? root.width : 0
            height: root.menuOpen ? root.height : 0
        }
        // The pill. While hidden it is a 3px sliver at the screen edge, which
        // the hot zone covers anyway.
        Region {
            x: Math.round(pill.x)
            y: Math.round(pill.y)
            width: root.menuOpen ? 0 : Math.round(pill.width)
            height: root.menuOpen ? 0 : Math.round(pill.height)
        }
        Region {
            x: 0
            y: root.height - root.hotZoneHeight
            width: (root.autohide && !root.menuOpen) ? root.width : 0
            height: (root.autohide && !root.menuOpen) ? root.hotZoneHeight : 0
        }
    }

    // A click anywhere in the dock window that is not on the menu or an icon
    // closes the menu (the focus grab only covers clicks in other windows).
    MouseArea {
        anchors.fill: parent
        enabled: root.menuOpen
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: root.closeMenu()
    }

    HoverHandler {
        id: dockHover
        onHoveredChanged: {
            if (dockHover.hovered) {
                hideDelay.stop()
                menuCloseDelay.stop()
                root.pointerHeld = true
            } else {
                hideDelay.restart()
                if (!root.isHyprland && root.menuOpen)
                    menuCloseDelay.restart()
            }
        }
    }

    // ==========================================
    // DOCK PILL
    // ==========================================
    Item {
        id: pill

        anchors.horizontalCenter: parent.horizontalCenter
        width: dockRow.implicitWidth + 2 * root.settings.pill.padding
        height: root.dockHeight

        // Gap between the pill's bottom edge and the window's, animated for the
        // autohide slide. The pill's y is derived from it rather than animated
        // directly, so the window growing to fit a context menu repositions the
        // pill instantly instead of sliding it.
        property real revealOffset: root.revealed
            ? root.settings.dock.marginBottom
            : -(height - 3)

        Behavior on revealOffset {
            NumberAnimation {
                duration: root.settings.pill.animationDuration
                easing.type: Easing.OutQuint
            }
        }

        y: parent.height - height - revealOffset

        Behavior on width {
            NumberAnimation {
                duration: root.settings.pill.animationDuration
                easing.type: Easing.OutQuint
            }
        }

        RectangularShadow {
            // Hidden while blur is on: the blur would end in a hard edge
            // around the background (see DockTheme.blurEnabled).
            visible: !DockTheme.blurEnabled
            anchors.fill: pillBg
            radius: pillBg.radius
            blur: 15
            color: Qt.rgba(DockTheme.shadow.r, DockTheme.shadow.g, DockTheme.shadow.b, 0.4)
        }

        // Background: fill + gradient border, each with its own opacity
        // (DockBackground). The shared opacity (theme.opacityFile) wins over
        // opacity.normal when it is set; the border follows it or stays at 80%
        // (theme.transparentBorderFile).
        DockBackground {
            id: pillBg
            anchors.fill: parent
            radius: root.settings.pill.radius
            borderWidth: root.settings.border.width
            fillOpacity: DockTheme.globalOpacity >= 0
                ? DockTheme.globalOpacity / 100
                : root.settings.opacity.normal

            // Border colors come from the settings file; empty strings fall
            // back to the dynamic wallpaper theme.
            colorTop: root.settings.border.colorTop !== ""
                ? root.settings.border.colorTop
                : DockTheme.primary
            colorBottom: root.settings.border.colorBottom !== ""
                ? root.settings.border.colorBottom
                : DockTheme.on_primary
        }

        RowLayout {
            id: dockRow
            anchors.centerIn: parent
            spacing: root.settings.dock.spacing

            // Application launcher (left click) and dock menu (right click), at
            // the very left. dock.launcherButton hides it together with the
            // divider; the settings dialog then stays reachable through the
            // sidebar or `qs ipc call dock settings`. Hidden items take no
            // room in the row.
            DockLauncherButton {
                visible: DockSettings.launcherButton
                command: root.settings.dock.launcherCommand
                iconSize: root.settings.dock.iconSize
                dockWindow: root
                Layout.alignment: Qt.AlignVCenter

                onReloadRequested: {
                    DockSettings.reloadSettings()
                    DockTheme.reload()
                }
                onSettingsRequested: DockSettings.dialogOpen = true
                // dock.editorCommand, falling back to xdg-open (see editConfig).
                onEditConfigRequested: DockSettings.editConfig()
            }

            // Divider between the launcher button and the apps, so the button
            // does not read as another app icon.
            Rectangle {
                visible: DockSettings.launcherButton
                Layout.alignment: Qt.AlignVCenter
                // Lifts it 2px, in line with the icons (see DockItem).
                Layout.bottomMargin: 4
                implicitWidth: 1
                implicitHeight: Math.round(root.settings.dock.iconSize * 0.75)
                color: DockTheme.primary
            }

            Repeater {
                model: root.dockEntries

                delegate: DockItem {
                    id: dockItem
                    required property var modelData
                    required property int index

                    entry: modelData
                    itemIndex: index
                    iconSize: root.settings.dock.iconSize
                    dockWindow: root
                    Layout.alignment: Qt.AlignVCenter

                    onPinRequested: key => root.pinApp(key)
                    onUnpinRequested: key => root.unpinApp(key)
                }
            }
        }
    }

    // ==========================================
    // CONTEXT MENU
    // ==========================================
    // Declared after the pill so it draws on top of it, and centered over the
    // item it belongs to, clamped to stay on screen.
    DockMenu {
        id: contextMenu

        x: {
            if (!root.menuItem)
                return 0
            const center = pill.x + dockRow.x + root.menuItem.x
                + root.menuItem.width / 2
            return Math.max(8, Math.min(root.width - width - 8, center - width / 2))
        }
        y: pill.y - height - 8

        onCloseRequested: root.closeMenu()
    }
}
