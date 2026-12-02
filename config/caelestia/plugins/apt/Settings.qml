// tomos :: caelestia plugin — apt updates (settings)
//
// Shown in Nexus > Plugins, where the other settings live, instead of a pill
// floating on the desktop. `apt list --upgradable` needs no root, so this stays
// a read-only status card. When the image ships no package lists (the build
// clears them) it says so instead of claiming the system is current.
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.components
import qs.modules.nexus.common
import Caelestia.Config
import Caelestia.I18n

ConnectedRect {
    id: root

    first: true
    last: true
    implicitHeight: column.implicitHeight + Tokens.padding.largeIncreased * 2

    property var packages: []
    property bool noLists: false
    property bool checking: true

    readonly property int count: packages.length
    readonly property var shown: packages.slice(0, 8)
    readonly property string moreText: count > 8 ? Tr.tr("and %1 more").arg(count - 8) : ""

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

    ColumnLayout {
        id: column

        anchors.fill: parent
        anchors.margins: Tokens.padding.largeIncreased
        spacing: Tokens.spacing.extraSmall / 2

        StyledText {
            text: Tr.tr("apt updates")
            font: Tokens.font.title.small
        }

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Colours.palette.m3outlineVariant
            font: Tokens.font.body.small
            text: root.checking ? Tr.tr("Reading the package lists…")
                : root.noLists ? Tr.tr("This image ships no package lists, so updates cannot be checked.")
                : root.count === 0 ? Tr.tr("No upgradable packages: the system is up to date.")
                : Tr.tr("%1 package(s) can be upgraded.").arg(root.count)
        }

        Repeater {
            model: root.shown

            StyledText {
                required property string modelData

                Layout.fillWidth: true
                font: Tokens.font.body.small
                text: modelData
            }
        }

        StyledText {
            visible: root.moreText.length > 0
            color: Colours.palette.m3outlineVariant
            font: Tokens.font.body.small
            text: root.moreText
        }
    }

    Process {
        id: listing

        // One command, so an empty list directory is reported as such rather
        // than as "no updates".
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
}
