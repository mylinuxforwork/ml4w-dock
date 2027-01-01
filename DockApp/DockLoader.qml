import Quickshell
import Quickshell.Io
import QtQuick
import qs.DockApp

// Owns the dock's lifecycle. The DockWindow — and with it the Wayland layer
// surface, the toplevel tracking and the desktop entry lookups — is created
// only while dock.enabled is true, so a dock turned off in the settings costs
// nothing at startup.
//
// The dock IPC therefore lives here and not in DockWindow: enabling a dock that
// is not loaded has to reach a handler that exists either way. Everything that
// needs the window itself (autohide, reload) goes through DockSettings, which
// the window follows.
Scope {
    id: root

    IpcHandler {
        target: "dock"
        function toggle(): void { DockSettings.setEnabled(!DockSettings.enabled) }
        // Named enable/disable rather than show/hide: "show" is a reserved
        // subcommand of "qs ipc" and would never reach the function.
        function enable(): void { DockSettings.setEnabled(true) }
        function disable(): void { DockSettings.setEnabled(false) }
        function autohideOn(): void { DockSettings.setAutohide(true) }
        function autohideOff(): void { DockSettings.setAutohide(false) }
        function autohideToggle(): void {
            DockSettings.setAutohide(!DockSettings.autohide)
        }
        // Re-read config.json from disk and apply the changes.
        function reload(): void {
            DockSettings.reloadSettings()
            DockTheme.reload()
        }
        // Open the settings dialog.
        function settings(): void { DockSettings.dialogOpen = true }
        // Open config.json in dock.editorCommand (or xdg-open).
        function edit(): void { DockSettings.editConfig() }
    }

    // Waits for the settings files before building the window, so the dock is
    // created once with the values from disk. See DockSettings.ready.
    LazyLoader {
        active: DockSettings.ready && DockSettings.enabled && !root.remapping
        DockWindow {}
    }

    // Rebuild the dock after the set of outputs changes. On resume from
    // hibernate (and on a monitor unplug/replug) Hyprland drops the output, the
    // layer surface is closed, and Quickshell does not recreate it when the
    // output comes back. Recreate the window once the outputs have settled.
    property bool remapping: false
    Connections {
        target: Quickshell
        function onScreensChanged() {
            root.remapping = true
            remapTimer.restart()
        }
    }
    Timer {
        id: remapTimer
        interval: 500
        onTriggered: root.remapping = false
    }

    // The settings dialog, built only while it is open. Separate from the dock
    // window above so it outlives the dock being turned off.
    LazyLoader {
        active: DockSettings.dialogOpen
        DockSettingsWindow {}
    }
}
