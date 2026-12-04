// tomos :: caelestia plugin — login screen (settings)
//
// ly is the default login screen; TDM (greetd + the TomOS greeter) is installed
// beside it. Switching rewrites display-manager.service and the unit enablement,
// so the buttons run the same tomos-dm script a terminal would, through pkexec.
//
// Once TDM is the active screen the card also carries its settings: the theme
// and background are lines in /etc/tdm/greeter.conf, and two-factor sign-in is
// an authenticator-app secret in ~/.google_authenticator plus the PAM line that
// asks for the code. The greeter reads both on every sign-in, so nothing here
// needs a restart. File edits go through pkexec tomos-tdm-settings; enrolling
// your own account runs `tdm 2fa enable` as you, exactly as the docs describe.
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.components
import qs.components.controls
import qs.services
import qs.modules.nexus.common
import Caelestia.Config
import Caelestia.I18n

ConnectedRect {
    id: root

    first: true
    last: true
    implicitHeight: column.implicitHeight + Tokens.padding.largeIncreased * 2

    // "ly", "tdm", or "" while the status is still being read.
    property string current: ""
    property bool busy: false
    property string message: ""

    // Read straight from /etc/tdm/greeter.conf.
    property string theme: ""
    property string background: ""
    property string backgroundDraft: ""

    // `tdm 2fa status` output and the secret printed by `tdm 2fa enable`.
    property string twofaStatus: ""
    property string enrollOutput: ""

    readonly property bool tdmActive: current === "tdm"
    readonly property var themes: ["neon", "dark", "light", "high-contrast"]

    // A text field scrolls itself so the cursor stays visible, and a path is
    // wider than this card: left alone it shows the end of the path with the
    // start cut off. Put the cursor back at the start whenever the file changes.
    onBackgroundChanged: {
        backgroundField.text = root.background;
        backgroundField.cursorPosition = 0;
    }

    function apply(text: string): void {
        const link = text.trim();
        current = link.includes("greetd") ? "tdm" : (link.includes("ly@") || link.includes("ly.service")) ? "ly" : "";
        busy = false;
        readSettings();
    }

    function readSettings(): void {
        conf.running = false;
        conf.running = true;
        twofa.running = false;
        twofa.running = true;
    }

    function refresh(): void {
        busy = true;
        status.running = false;
        status.running = true;
    }

    function choose(target: string): void {
        busy = true;
        message = "";
        switchTo.command = ["/usr/bin/pkexec", "/usr/bin/tomos-dm", target];
        switchTo.running = false;
        switchTo.running = true;
    }

    function runHelper(args: var): void {
        busy = true;
        message = "";
        helper.command = ["/usr/bin/pkexec", "/usr/bin/tomos-tdm-settings"].concat(args);
        helper.running = false;
        helper.running = true;
    }

    function setTheme(name: string): void {
        runHelper(["theme", name]);
    }

    function setBackground(path: string): void {
        runHelper(["background", path]);
    }

    // Two steps: make the greetd PAM stack ask for a code (root, through
    // pkexec), then write your own secret as you. The module uses nullok, so
    // accounts without a secret keep signing in with the password alone.
    function enroll(): void {
        message = "";
        enrollOutput = "";
        busy = true;
        pamOn.running = false;
        pamOn.running = true;
    }

    function disenroll(): void {
        message = "";
        enrollOutput = "";
        disable.running = false;
        disable.running = true;
    }

    Component.onCompleted: refresh()

    ColumnLayout {
        id: column

        anchors.fill: parent
        anchors.margins: Tokens.padding.largeIncreased
        spacing: Tokens.spacing.extraSmall / 2

        StyledText {
            text: Tr.tr("login screen")
            font: Tokens.font.title.small
        }

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Colours.palette.m3outlineVariant
            font: Tokens.font.body.small
            text: root.current === "tdm" ? Tr.tr("TDM (greetd) is the active login screen.")
                : root.current === "ly" ? Tr.tr("ly is the active login screen. It is the default.")
                : Tr.tr("Reading the current login screen…")
        }

        RowLayout {
            spacing: Tokens.spacing.extraSmall

            TextButton {
                type: TextButton.Filled
                text: Tr.tr("Use ly (default)")
                disabled: root.busy || root.current === "ly"
                onClicked: root.choose("ly")
            }

            TextButton {
                type: TextButton.Text
                text: Tr.tr("Use TDM")
                disabled: root.busy || root.current === "tdm"
                onClicked: root.choose("tdm")
            }
        }

        // --- TDM settings, only while TDM is the login screen -----------------
        StyledText {
            Layout.topMargin: Tokens.padding.largeIncreased
            visible: root.tdmActive
            text: Tr.tr("TDM appearance")
            font: Tokens.font.title.small
        }

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            visible: root.tdmActive
            color: Colours.palette.m3outlineVariant
            font: Tokens.font.body.small
            text: Tr.tr("Changes apply to the next sign-in. The greeter reads /etc/tdm/greeter.conf.")
        }

        RowLayout {
            visible: root.tdmActive
            spacing: Tokens.spacing.extraSmall

            Repeater {
                model: root.themes

                TextButton {
                    required property string modelData

                    type: root.theme === modelData ? TextButton.Filled : TextButton.Text
                    text: modelData
                    disabled: root.busy
                    onClicked: root.setTheme(modelData)
                }
            }
        }

        // A plain StyledTextField rather than TextFieldRow: that row is built to
        // be a whole settings entry, so it brings its own card background and a
        // fixed-width field. Nested in this card the field was too narrow for a
        // path and the placeholder spilled past the card's right edge.
        ColumnLayout {
            visible: root.tdmActive
            Layout.fillWidth: true
            spacing: Tokens.spacing.extraSmall / 2

            StyledTextField {
                id: backgroundField

                Layout.fillWidth: true
                placeholderText: Tr.tr("Background image")
                text: root.background
                // Track every keystroke: clicking Apply takes the focus away from
                // the field, so waiting for editingFinished would apply the old path.
                onTextEdited: root.backgroundDraft = text
            }

            // The hint wraps: a single long line in the field's supportingText
            // slot is not wrapped by the field and ran past the card's edge.
            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: Colours.palette.m3outlineVariant
                font: Tokens.font.body.small
                text: Tr.tr("For example /usr/share/backgrounds/tomos/wallpaper-eclipse.png")
            }
        }

        RowLayout {
            visible: root.tdmActive
            spacing: Tokens.spacing.extraSmall

            TextButton {
                type: TextButton.Filled
                text: Tr.tr("Apply background")
                disabled: root.busy || root.backgroundDraft.length === 0
                onClicked: root.setBackground(root.backgroundDraft)
            }

            TextButton {
                type: TextButton.Text
                text: Tr.tr("Restore default")
                disabled: root.busy
                onClicked: root.setBackground("default")
            }
        }

        StyledText {
            Layout.topMargin: Tokens.padding.largeIncreased
            visible: root.tdmActive
            text: Tr.tr("Two-factor sign-in")
            font: Tokens.font.title.small
        }

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            visible: root.tdmActive
            color: Colours.palette.m3outlineVariant
            font: Tokens.font.body.small
            text: Tr.tr("A six-digit code from an authenticator app, asked for after the password.")
        }

        StyledText {
            Layout.fillWidth: true
            visible: root.tdmActive && root.twofaStatus.length > 0
            wrapMode: Text.WordWrap
            color: Colours.palette.m3onSurfaceVariant
            font: Tokens.font.body.small
            text: root.twofaStatus
        }

        RowLayout {
            visible: root.tdmActive
            spacing: Tokens.spacing.extraSmall

            TextButton {
                type: TextButton.Filled
                text: Tr.tr("Set up 2FA")
                disabled: root.busy
                onClicked: root.enroll()
            }

            TextButton {
                type: TextButton.Text
                text: Tr.tr("Remove 2FA")
                disabled: root.busy
                onClicked: root.disenroll()
            }
        }

        TextEdit {
            Layout.fillWidth: true
            visible: root.tdmActive && root.enrollOutput.length > 0
            readOnly: true
            selectByMouse: true
            wrapMode: TextEdit.WrapAnywhere
            color: Colours.palette.m3onSurface
            selectionColor: Colours.palette.m3primary
            font.family: "monospace"
            font.pixelSize: Tokens.font.body.small.pixelSize
            text: root.enrollOutput
        }

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            color: Colours.palette.m3outlineVariant
            font: Tokens.font.body.small
            visible: text.length > 0
            text: root.message
        }
    }

    Process {
        id: status

        command: ["/usr/bin/tomos-dm", "status"]

        stdout: StdioCollector {
            onStreamFinished: root.apply(text)
        }

        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0)
                root.busy = false;
        }
    }

    Process {
        id: switchTo

        command: []

        onExited: (exitCode, exitStatus) => {
            root.busy = false;
            root.message = exitCode === 0 ? Tr.tr("The change applies now and at the next boot.") : Tr.tr("The login screen was not changed.");
            root.refresh();
        }
    }

    Process {
        id: conf

        command: ["sh", "-c", "grep -E '^(theme|background)[[:space:]]*=' /etc/tdm/greeter.conf 2>/dev/null || true"]

        stdout: StdioCollector {
            onStreamFinished: {
                for (const line of text.split("\n")) {
                    const at = line.indexOf("=");
                    if (at < 0)
                        continue;
                    const key = line.slice(0, at).trim();
                    const value = line.slice(at + 1).trim();
                    if (key === "theme")
                        root.theme = value;
                    else if (key === "background") {
                        root.background = value;
                        if (root.backgroundDraft.length === 0)
                            root.backgroundDraft = value;
                    }
                }
            }
        }
    }

    Process {
        id: helper

        command: []

        onExited: (exitCode, exitStatus) => {
            root.busy = false;
            root.message = exitCode === 0 ? Tr.tr("TDM settings saved.") : Tr.tr("The change was not saved.");
            root.readSettings();
        }
    }

    Process {
        id: twofa

        command: ["/usr/bin/tdm", "2fa", "status"]

        stdout: StdioCollector {
            onStreamFinished: {
                const lines = text.split("\n").filter(l => l.trim().length > 0);
                root.twofaStatus = lines.slice(0, 4).join("\n");
            }
        }
    }

    Process {
        id: pamOn

        command: ["/usr/bin/pkexec", "/usr/bin/tomos-tdm-settings", "2fa-pam", "on"]

        onExited: (exitCode, exitStatus) => {
            root.busy = false;
            if (exitCode !== 0) {
                root.message = Tr.tr("Could not enable two-factor in the PAM stack.");
                return;
            }
            enroll.running = false;
            enroll.running = true;
        }
    }

    Process {
        id: enroll

        command: ["/usr/bin/tdm", "2fa", "enable"]

        stdout: StdioCollector {
            onStreamFinished: root.enrollOutput = text.trim()
        }

        onExited: (exitCode, exitStatus) => {
            root.busy = false;
            root.message = exitCode === 0 ? Tr.tr("Scan the otpauth line with your authenticator app.") : Tr.tr("2FA setup failed.");
            root.readSettings();
        }
    }

    Process {
        id: disable

        command: ["/usr/bin/tdm", "2fa", "disable"]

        onExited: (exitCode, exitStatus) => {
            root.busy = false;
            root.message = exitCode === 0 ? Tr.tr("The authenticator secret was removed.") : Tr.tr("Could not remove the secret.");
            root.readSettings();
        }
    }
}
