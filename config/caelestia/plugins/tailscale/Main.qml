// tomos :: caelestia plugin — tailscale status
//
// The shell's bar entries are a fixed list of ids, so a plugin cannot add one;
// it owns its own layer-shell window instead. This one sits just under the bar
// on the right: a pill with a state dot and the tailnet address, which expands
// on click to the peer count, the exit node and the node name.
//
// Read-only on purpose. `tailscale status --json` works as a normal user
// against the daemon's socket, while up/down/login need root; a status widget
// that silently tries to escalate is worse than one that says "sign in".
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Item {
    id: root

    // NoState | NeedsLogin | NeedsMachineAuth | Stopped | Starting | Running
    property string backend: "checking"
    property string address: ""
    property string hostname: ""
    property int peersOnline: 0
    property int peersTotal: 0
    property bool hasExitNode: false
    property bool expanded: false
    // Set when tailscaled answered at all; an empty answer means it is not up.
    property bool answered: false
    property bool firstRun: true

    readonly property bool up: backend === "Running"
    readonly property color stateColour: up ? "#5ce1b0" : backend === "NeedsLogin" || backend === "NeedsMachineAuth" ? "#ffc46b" : firstRun ? "#8a8f98" : "#ff7a85"

    // Bindings, not functions: QML tracks the properties read here, so the pill
    // updates with the poller. A function call in a binding would freeze the text.
    readonly property string summaryText: {
        if (firstRun) return "tailscale · checking";
        if (!answered) return "tailscale · daemon off";
        if (up) return address ? `tailscale · ${address}` : "tailscale · up";
        if (backend === "NeedsLogin" || backend === "NeedsMachineAuth") return "tailscale · sign in";
        if (backend === "Stopped") return "tailscale · off";
        if (backend === "Starting") return "tailscale · starting";
        return `tailscale · ${backend.toLowerCase()}`;
    }

    readonly property string detailText: {
        if (firstRun) return "asking tailscaled for its status";
        if (!answered) return "tailscaled is not answering on /run/tailscale/tailscaled.sock";
        if (backend === "NeedsLogin" || backend === "NeedsMachineAuth") return "run `tailscale up` to join this machine to a tailnet";
        return `${peersOnline}/${peersTotal} peers online`;
    }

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

    Process {
        id: status

        command: ["tailscale", "status", "--json"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: root.apply(text)
        }

        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0 && !root.answered) {
                root.answered = false;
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

    PanelWindow {
        id: window

        anchors.top: true
        anchors.right: true
        margins.top: 46
        margins.right: 12

        implicitWidth: column.implicitWidth + 22
        implicitHeight: column.implicitHeight + 12
        color: "transparent"
        visible: true

        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "caelestia-plugin-tailscale"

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
                visible: root.expanded
                spacing: 2

                Text {
                    text: root.detailText
                    color: "#a9adb8"
                    font.pixelSize: 11
                }

                Text {
                    visible: root.up && root.hostname.length > 0
                    text: root.hostname + (root.hasExitNode ? " · exit node" : "")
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
