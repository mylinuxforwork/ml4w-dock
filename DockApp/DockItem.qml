import Quickshell
import Quickshell.Wayland
import QtQuick
import QtQuick.Effects
import qs.DockApp

// One app in the dock: its icon, a running/focused indicator, a tooltip with
// the app name and a right-click menu to pin or unpin it.
Item {
    id: item

    // { key, appId, desktopEntry, name, iconSource, windows, pinned } — built by
    // DockWindow, which owns the desktop-entry lookup.
    property var entry: null
    property int iconSize: 32
    // The dock window. It owns the (single) context menu, which is drawn inside
    // its own surface — see DockMenu for why it is not a popup window.
    property var dockWindow: null

    // Whether the open context menu belongs to this item.
    readonly property bool menuOpen: item.dockWindow
        && item.dockWindow.menuItem === item

    signal pinRequested(string key)
    signal unpinRequested(string key)

    readonly property var windows: item.entry ? item.entry.windows : []
    readonly property bool running: item.windows.length > 0
    readonly property bool pinned: item.entry ? item.entry.pinned : false
    readonly property var desktopEntry: item.entry ? item.entry.desktopEntry : null
    readonly property string appName: item.entry ? item.entry.name : ""
    readonly property string iconSource: item.entry ? item.entry.iconSource : ""

    // Whether one of this app's windows is the focused one.
    readonly property bool active: {
        const focused = ToplevelManager.activeToplevel
        if (!focused)
            return false
        for (let i = 0; i < item.windows.length; i++)
            if (item.windows[i] === focused)
                return true
        return false
    }

    readonly property bool highlighted: (itemMouse.containsMouse
        && !(item.dockWindow && item.dockWindow.dragging)) || item.menuOpen
        || item.dragged

    implicitWidth: item.iconSize + 16
    implicitHeight: item.iconSize + 18

    // --- DRAG TO REORDER ---
    // Position in the dock's item list; pinned items come first, so for them it
    // is also their position in the pinned group.
    property int itemIndex: -1
    // Whether this item is the one being dragged, and how far it has been
    // moved from its slot (in the row's coordinates).
    readonly property bool dragged: item.dockWindow !== null
        && item.dockWindow.dragFrom === item.itemIndex && item.itemIndex >= 0
    property real dragOffset: 0
    // Where the press started, in the row's coordinates; the item itself moves
    // during the drag, so its own coordinates would drift with it.
    property real pressX: 0
    // Pointer travel before a press on a pinned icon becomes a drag, so a
    // slightly shaky click still counts as a click.
    readonly property int dragThreshold: 8

    // Horizontal displacement: the dragged icon follows the pointer, and the
    // icons between its old and its new slot step aside by one slot.
    readonly property real shift: {
        const dock = item.dockWindow
        if (!dock || !dock.dragging)
            return 0
        if (item.dragged)
            return item.dragOffset
        const from = dock.dragFrom
        const to = dock.dragTo
        const i = item.itemIndex
        if (from < to && i > from && i <= to)
            return -dock.slotWidth
        if (to < from && i >= to && i < from)
            return dock.slotWidth
        return 0
    }

    // Drawn above its neighbours while dragged.
    z: item.dragged ? 1 : 0

    transform: Translate {
        x: item.shift
        Behavior on x {
            enabled: !item.dragged
            NumberAnimation { duration: 200; easing.type: Easing.OutQuint }
        }
    }

    function rowX(mouse): real {
        return itemMouse.mapToItem(item.parent, mouse.x, 0).x
    }

    function updateDrag(mouse): void {
        const dock = item.dockWindow
        const slot = dock.slotWidth
        // Kept within the pinned group: pinned apps cannot be dropped among the
        // running ones.
        const minOffset = -item.itemIndex * slot
        const maxOffset = (dock.pinnedCount - 1 - item.itemIndex) * slot
        item.dragOffset = Math.max(minOffset,
            Math.min(maxOffset, item.rowX(mouse) - item.pressX))
        dock.dragTo = Math.max(0, Math.min(dock.pinnedCount - 1,
            item.itemIndex + Math.round(item.dragOffset / slot)))
    }

    // A model update (a window opening, say) rebuilds every delegate; one that
    // goes away mid-drag must not leave the dock in drag mode.
    Component.onDestruction: {
        if (item.dragged)
            item.dockWindow.cancelDrag()
    }

    // --- ACTIONS ---
    function launch(): void {
        if (item.desktopEntry) {
            item.desktopEntry.execute()
            return
        }
        // No desktop entry (e.g. a pinned id inherited from nwg-dock whose app
        // ships none): run the id as a command, which is what that id is.
        if (item.entry && item.entry.appId)
            Quickshell.execDetached(["bash", "-c", item.entry.appId])
    }

    // Focus the app: its only window, or — when it has several — the one after
    // the currently focused one, so repeated clicks cycle through them.
    function activate(): void {
        if (!item.running) {
            item.launch()
            return
        }
        if (item.windows.length === 1) {
            item.windows[0].activate()
            return
        }
        let index = -1
        const focused = ToplevelManager.activeToplevel
        for (let i = 0; i < item.windows.length; i++)
            if (item.windows[i] === focused)
                index = i
        item.windows[(index + 1) % item.windows.length].activate()
    }

    function closeWindows(): void {
        // Copy first: closing mutates the toplevel list this array comes from.
        const list = item.windows.slice()
        for (let i = 0; i < list.length; i++)
            list[i].close()
    }

    // Entries for the right-click menu, rebuilt each time it opens.
    function menuActions(): var {
        let actions = []
        if (item.pinned)
            actions.push({ "label": "Unpin from Dock",
                           "callback": () => item.unpinRequested(item.entry.key) })
        else
            actions.push({ "label": "Pin to Dock",
                           "callback": () => item.pinRequested(item.entry.key) })
        actions.push({ "label": item.running ? "New Window" : "Launch",
                       "callback": () => item.launch() })
        if (item.running)
            actions.push({ "label": item.windows.length > 1
                               ? "Close All Windows" : "Close Window",
                           "callback": () => item.closeWindows() })
        // With the launcher button hidden its menu is gone, and with it the
        // way to the settings dialog; pinned apps offer it instead.
        if (item.pinned && !DockSettings.launcherButton)
            actions.push({ "label": "Dock Settings",
                           "callback": () => DockSettings.dialogOpen = true })
        return actions
    }

    // --- ICON ---
    // Accent circle behind the icon on hover, matching the status bar buttons.
    Rectangle {
        id: hoverBg
        anchors.centerIn: iconImage
        width: item.iconSize + 14
        height: item.iconSize + 14
        radius: width / 2
        color: item.highlighted ? DockTheme.primary : "transparent"
        opacity: item.highlighted ? 0.25 : 0

        Behavior on color {
            ColorAnimation { duration: 500; easing.type: Easing.OutQuint }
        }
        Behavior on opacity {
            NumberAnimation { duration: 300; easing.type: Easing.OutQuint }
        }
    }

    Image {
        id: iconImage
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: parent.verticalCenter
        // Like nwg-dock, the icon sits a touch above the true centre so the
        // running indicator below it does not feel cramped.
        anchors.verticalCenterOffset: -2
        source: item.iconSource
        width: item.iconSize
        height: item.iconSize
        sourceSize.width: item.iconSize * 2
        sourceSize.height: item.iconSize * 2
        fillMode: Image.PreserveAspectFit
        // Pinned apps that are not running are dimmed, like in nwg-dock.
        opacity: item.running ? 1 : 0.55
        scale: item.highlighted ? 1.12 : 1

        Behavior on opacity {
            NumberAnimation { duration: 300; easing.type: Easing.OutQuint }
        }
        Behavior on scale {
            NumberAnimation { duration: 300; easing.type: Easing.OutQuint }
        }
    }

    // --- RUNNING INDICATOR ---
    // A dot below the icon for a running app; it widens into a short bar while
    // one of its windows has focus. The icon stays centred in the dock, so the
    // indicator sits in the small gap left below it.
    Rectangle {
        id: indicator
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 0
        height: 4
        width: item.active ? 14 : 4
        radius: 2
        color: DockTheme.primary
        opacity: item.running ? 1 : 0

        Behavior on width {
            NumberAnimation { duration: 350; easing.type: Easing.OutQuint }
        }
        Behavior on opacity {
            NumberAnimation { duration: 300; easing.type: Easing.OutQuint }
        }
    }

    MouseArea {
        id: itemMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: item.dragged ? Qt.ClosedHandCursor : Qt.PointingHandCursor
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
        // Keeps the pointer while dragging, even outside the item.
        preventStealing: true

        // Set once a press has turned into a drag, so its release is not also
        // taken as a click.
        property bool wasDragged: false

        onPressed: (mouse) => {
            itemMouse.wasDragged = false
            item.pressX = item.rowX(mouse)
        }

        onPositionChanged: (mouse) => {
            if (!(itemMouse.pressedButtons & Qt.LeftButton) || !item.dockWindow)
                return
            if (!item.dragged) {
                if (!item.pinned || item.dockWindow.pinnedCount < 2
                        || Math.abs(item.rowX(mouse) - item.pressX)
                            < item.dragThreshold)
                    return
                tooltipTimer.stop()
                tooltip.visible = false
                itemMouse.wasDragged = true
                item.dragOffset = 0
                item.dockWindow.beginDrag(item.itemIndex)
            }
            item.updateDrag(mouse)
        }

        onReleased: (mouse) => {
            if (item.dragged && mouse.button === Qt.LeftButton)
                item.dockWindow.finishDrag()
        }

        onCanceled: {
            if (item.dragged)
                item.dockWindow.cancelDrag()
        }

        onClicked: (mouse) => {
            if (itemMouse.wasDragged) {
                itemMouse.wasDragged = false
                return
            }
            if (mouse.button === Qt.LeftButton) {
                item.activate()
            } else if (mouse.button === Qt.MiddleButton) {
                item.launch()
            } else if (mouse.button === Qt.RightButton) {
                if (!item.dockWindow)
                    return
                // A second right click on the same icon closes the menu again.
                if (item.menuOpen) {
                    item.dockWindow.closeMenu()
                    return
                }
                tooltipTimer.stop()
                tooltip.visible = false
                item.dockWindow.openMenuFor(item, item.menuActions())
            }
        }

        onEntered: tooltipTimer.restart()
        onExited: {
            tooltipTimer.stop()
            tooltip.visible = false
        }
    }

    // --- TOOLTIP ---
    Timer {
        id: tooltipTimer
        interval: 400
        onTriggered: {
            if (itemMouse.containsMouse && !item.menuOpen
                    && !(item.dockWindow && item.dockWindow.dragging))
                tooltip.visible = true
        }
    }

    PopupWindow {
        id: tooltip

        color: "transparent"
        implicitWidth: tooltipBg.implicitWidth
        implicitHeight: tooltipBg.implicitHeight

        // A partial anchor.rect collapses the anchor rectangle and the popup
        // never shows — the gap has to come from margins (see DockMenu).
        anchor.item: item
        anchor.edges: Edges.Top
        anchor.gravity: Edges.Top
        anchor.margins.bottom: 6

        Rectangle {
            id: tooltipBg
            anchors.centerIn: parent
            implicitWidth: tooltipText.implicitWidth + 20
            implicitHeight: tooltipText.implicitHeight + 12
            radius: 8
            color: DockTheme.surface_container_high
            border.width: 1
            border.color: DockTheme.outline_variant

            Text {
                id: tooltipText
                anchors.centerIn: parent
                text: item.windows.length > 1
                    ? item.appName + " (" + item.windows.length + ")"
                    : item.appName
                color: DockTheme.on_surface
                font.family: DockTheme.fontFamily
                font.pixelSize: 14
            }
        }
    }

}
