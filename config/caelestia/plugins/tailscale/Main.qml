// tomos :: caelestia plugin — tailscale status (hook)
//
// The plugin's UI is Settings.qml and shows up in Nexus > Plugins; this file
// exists only because the shell's plugin host loads Main.qml for every enabled
// plugin and switches off a plugin that has none. It creates no window, so
// nothing is drawn on the desktop.
import QtQuick

Item {
    visible: false
    implicitWidth: 0
    implicitHeight: 0
}
