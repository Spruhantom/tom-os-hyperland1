// tomos :: caelestia plugin — apt updates
//
// A pill under the bar on the left with the number of upgradable packages; a
// click expands the first few names. `apt list --upgradable` needs no root, so
// this stays a read-only status widget. When the image ships no package lists
// (the build clears them) it says so instead of claiming the system is current.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Item {
    id: root

    property var packages: []
    property bool noLists: false
    property bool checking: true
    property bool expanded: false

    readonly property int count: packages.length
    readonly property color stateColour: noLists ? "#8a8f98" : count > 0 ? "#ffc46b" : "#5ce1b0"

    // Bindings, not functions: QML tracks the properties read here, so the pill
    // follows the poller. A function call in a binding would freeze the text.
    readonly property string summaryText: {
        if (checking) return "apt · reading";
        if (noLists) return "apt · no lists";
        if (count === 0) return "apt · up to date";
        return `apt · ${count} update${count === 1 ? "" : "s"}`;
    }

    readonly property var shownPackages: packages.slice(0, 8)
    readonly property string moreText: count > 8 ? `+${count - 8} more` : ""

    function apply(text: string): void {
        checking = false;

        const lines = text.split("\n").map(l => l.trim()).filter(l => l.length > 0);
        noLists = lines.length > 0 && lines[0] === "__NOLISTS__";
        packages = noLists ? [] : lines;
    }

    function refresh(): void {
        checking = true;
        listing.running = false;
        listing.running = true;
    }

    Component.onCompleted: refresh()

    Process {
        id: listing

        // One command, so an empty list directory is reported as such rather
        // than as "0 updates".
        command: ["sh", "-c", "if [ -z \"$(ls /var/lib/apt/lists 2>/dev/null | head -1)\" ]; then echo __NOLISTS__; else apt list --upgradable 2>/dev/null | tail -n +2 | cut -d/ -f1; fi"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: root.apply(text)
        }

        onExited: (exitCode, exitStatus) => root.checking = false
    }

    Timer {
        interval: 300000
        running: true
        repeat: true
        onTriggered: root.refresh()
    }

    PanelWindow {
        id: window

        anchors.top: true
        anchors.left: true
        margins.top: 46
        margins.left: 12

        implicitWidth: column.implicitWidth + 22
        implicitHeight: column.implicitHeight + 12
        color: "transparent"
        visible: true

        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "caelestia-plugin-apt"

        Rectangle {
            anchors.fill: parent
            radius: parent.height / 2
            color: "#e6181b22"
            border.width: 1
            border.color: Qt.alpha(root.stateColour, 0.55)
        }

        Column {
            id: column

            anchors.centerIn: parent
            spacing: 4

            Row {
                spacing: 7

                Rectangle {
                    width: 7
                    height: 7
                    radius: 3.5
                    color: root.stateColour
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    text: root.summaryText
                    color: "#e8eaf0"
                    font.pixelSize: 12
                    font.family: "sans-serif"
                }
            }

            Column {
                visible: root.expanded && root.count > 0
                spacing: 1

                Repeater {
                    model: root.shownPackages

                    Text {
                        required property string modelData
                        text: modelData
                        color: "#a9adb8"
                        font.pixelSize: 11
                    }
                }

                Text {
                    text: root.moreText
                    visible: root.moreText.length > 0
                    color: "#a9adb8"
                    font.pixelSize: 11
                }
            }
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: root.expanded = !root.expanded
        }
    }
}
