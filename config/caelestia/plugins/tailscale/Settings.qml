// tomos :: caelestia plugin — tailscale status (settings)
//
// Shown in Nexus > Plugins rather than as a desktop pill. Read-only on purpose:
// `tailscale status --json` works as a normal user against the daemon's socket,
// while up/down/login need root; a status card that silently escalates is worse
// than one that says "sign in".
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

    // NoState | NeedsLogin | NeedsMachineAuth | Stopped | Starting | Running
    property string backend: "checking"
    property string address: ""
    property string hostname: ""
    property int peersOnline: 0
    property int peersTotal: 0
    property bool hasExitNode: false
    // Set when tailscaled answered at all; an empty answer means it is not up.
    property bool answered: false
    property bool firstRun: true

    readonly property bool up: backend === "Running"

    function apply(text: string): void {
        let data = {};
        try {
            data = JSON.parse(text);
        } catch (error) {
            // No daemon: the CLI prints its complaint on stderr and nothing here.
            answered = false;
            firstRun = false;
            backend = "unknown";
            return;
        }

        answered = true;
        firstRun = false;
        backend = data.BackendState ?? "unknown";

        const self = data.Self ?? {};
        hostname = self.HostName ?? "";
        address = (self.TailscaleIPs ?? []).find(a => !a.includes(":")) ?? "";

        peersTotal = 0;
        peersOnline = 0;
        const peers = data.Peer ?? {};
        for (const key in peers) {
            ++peersTotal;
            if (peers[key]?.Online === true) ++peersOnline;
        }

        hasExitNode = data.ExitNodeStatus !== null && data.ExitNodeStatus !== undefined;
    }

    function refresh(): void {
        status.running = false;
        status.running = true;
    }

    Component.onCompleted: refresh()

    readonly property string stateText: {
        if (firstRun) return Tr.tr("Asking tailscaled for its status…");
        if (!answered) return Tr.tr("tailscaled is not answering on /run/tailscale/tailscaled.sock.");
        if (up) return address ? Tr.tr("Up as %1.").arg(address) : Tr.tr("Up.");
        if (backend === "NeedsLogin" || backend === "NeedsMachineAuth") return Tr.tr("Run `tailscale up` to join this machine to a tailnet.");
        if (backend === "Stopped") return Tr.tr("The daemon is stopped.");
        if (backend === "Starting") return Tr.tr("The daemon is starting.");
        return Tr.tr("State: %1.").arg(backend);
    }

    readonly property string peerText: {
        if (!answered || !up) return "";
        return Tr.tr("%1 of %2 peers online").arg(peersOnline).arg(peersTotal);
    }

    readonly property string exitText: up && hasExitNode ? Tr.tr("Exit node in use.") : ""

    ColumnLayout {
        id: column

        anchors.fill: parent
        anchors.margins: Tokens.padding.largeIncreased
        spacing: Tokens.spacing.extraSmall / 2

        StyledText {
            text: Tr.tr("tailscale")
            font: Tokens.font.title.small
        }

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Colours.palette.m3outlineVariant
            font: Tokens.font.body.small
            text: root.stateText
        }

        StyledText {
            visible: root.hostname.length > 0 && root.up
            font: Tokens.font.body.small
            text: root.hostname
        }

        StyledText {
            visible: text.length > 0
            color: Colours.palette.m3outlineVariant
            font: Tokens.font.body.small
            text: root.peerText
        }

        StyledText {
            visible: text.length > 0
            color: Colours.palette.m3outlineVariant
            font: Tokens.font.body.small
            text: root.exitText
        }
    }

    Process {
        id: status

        command: ["tailscale", "status", "--json"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: root.apply(text)
        }

        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0 && !root.answered) {
                root.firstRun = false;
                root.backend = "unknown";
            }
        }
    }

    Timer {
        interval: 15000
        running: true
        repeat: true
        onTriggered: root.refresh()
    }
}
