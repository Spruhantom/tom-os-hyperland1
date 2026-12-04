// tomos :: caelestia plugin — login screen (settings)
//
// ly is the default login screen; TDM (greetd + the TomOS greeter) is installed
// beside it. Switching rewrites display-manager.service and the unit enablement,
// so the buttons run the same tomos-dm script a terminal would, through pkexec.
// Because that switch restarts the unit it points at, it ends the current
// session, so the card asks first instead of logging the user out on a click.
//
// Once TDM is the active screen the card also carries its settings: the theme,
// background, display scale, keyboard layout, screen blanking, screen-reader
// support and two-factor sign-in. All of them are lines in /etc/tdm/greeter.conf
// (2FA is an authenticator-app secret in ~/.google_authenticator plus the PAM
// line that asks for the code). The greeter reads both on every sign-in, so
// nothing here needs a restart. File edits go through pkexec tomos-tdm-settings;
// enrolling your own account runs `tdm 2fa enable` as you, exactly as the docs
// describe.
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
    property string theme: "neon"
    property string background: ""
    property string backgroundDraft: ""
    // The last value read back from the file, so a saved change replaces the
    // draft while an unsaved one is left alone.
    property string appliedBackground: ""
    property bool accessibility: false
    property string dmScale: "auto"
    property string keyboardLayout: ""
    property string keyboardDraft: ""
    property int blankAfter: 0

    // `tdm 2fa status` output, the secret printed by `tdm 2fa enable`, and the
    // QR image qrencode draws from that secret's otpauth line.
    property string twofaStatus: ""
    property string enrollOutput: ""
    property string qrSource: ""
    readonly property string qrPath: "/tmp/tomos-2fa-qr.png"
    property int qrStamp: 0

    // The switch target waiting for confirmation ("ly" or "tdm").
    property string confirmSwitch: ""

    // Wallpapers the greeter can be pointed at, one absolute path per entry.
    property var wallpapers: []

    readonly property bool tdmActive: current === "tdm"
    readonly property var themes: ["neon", "dark", "light", "high-contrast"]
    readonly property var scaleChoices: [{ value: "auto", label: "Auto" }, { value: "1", label: "1x" }, { value: "1.25", label: "1.25x" }, { value: "1.5", label: "1.5x" }, { value: "2", label: "2x" }]
    readonly property var blankChoices: [{ value: 0, label: "Never" }, { value: 300, label: "5 min" }, { value: 600, label: "10 min" }, { value: 1800, label: "30 min" }]
    readonly property string wallpaperDir: "/usr/share/backgrounds/tomos"

    // The greeter's own palettes (vendor/Tomos-display-manager/src/bin/greeter.rs),
    // so the preview below is drawn in the theme that will actually be used.
    readonly property var palettes: ({
            "neon": { bg: "#0a0a12", accent: "#ff2d96", muted: "#8a8aa0" },
            "dark": { bg: "#101318", accent: "#37d9ff", muted: "#8da3b8" },
            "light": { bg: "#f5f7fa", accent: "#c2006a", muted: "#40566a" },
            "high-contrast": { bg: "#000000", accent: "#ffff00", muted: "#ffffff" }
        })
    readonly property var palette: palettes[theme] !== undefined ? palettes[theme] : palettes.neon

    // A text field scrolls itself so the cursor stays visible, and a path is
    // wider than this card: left alone it shows the end of the path with the
    // start cut off. Put the cursor back at the start when something other than
    // typing changes the path (the file, or a wallpaper picked below).
    onBackgroundDraftChanged: {
        if (backgroundField.text !== root.backgroundDraft) {
            backgroundField.text = root.backgroundDraft;
            backgroundField.cursorPosition = 0;
        }
    }

    // Same reason as the background: a layout name is short, but the field
    // should still show it from the start rather than from the cursor.
    onKeyboardLayoutChanged: {
        layoutField.text = root.keyboardLayout;
        layoutField.cursorPosition = 0;
    }

    function shade(colour, alpha) {
        const a = Math.round(Math.max(0, Math.min(1, alpha)) * 255).toString(16).padStart(2, "0");
        return "#" + a + colour.slice(1);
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

    // Switching restarts the login screen's unit, which ends this session, so
    // the click only arms the question and doSwitch() carries it out.
    function askSwitch(target: string): void {
        message = "";
        confirmSwitch = target;
    }

    function doSwitch(): void {
        const target = confirmSwitch;
        confirmSwitch = "";
        if (target.length === 0)
            return;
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

    function setAccessibility(on: boolean): void {
        accessibility = on;
        runHelper(["accessibility", on ? "on" : "off"]);
    }

    function setScale(value: string): void {
        runHelper(["scale", value]);
    }

    function setKeyboardLayout(layout: string): void {
        runHelper(["keyboard-layout", layout]);
    }

    function setBlankAfter(seconds: int): void {
        runHelper(["blank-after", String(seconds)]);
    }

    // Two steps: make the greetd PAM stack ask for a code (root, through
    // pkexec), then write your own secret as you. The module uses nullok, so
    // accounts without a secret keep signing in with the password alone.
    function enroll(): void {
        message = "";
        enrollOutput = "";
        qrSource = "";
        busy = true;
        pamOn.running = false;
        pamOn.running = true;
    }

    function disenroll(): void {
        message = "";
        enrollOutput = "";
        qrSource = "";
        disable.running = false;
        disable.running = true;
    }

    // The enrollment output carries the otpauth line; an authenticator app
    // cannot scan a line of text, so draw it. qrencode is optional: without it
    // the line stays readable in the field below.
    function showQr(): void {
        const match = enrollOutput.match(/otpauth:\/\/[^\s]+/);
        if (!match) {
            qrSource = "";
            return;
        }
        qrEncode.command = ["sh", "-c", "command -v qrencode >/dev/null 2>&1 || exit 1; rm -f \"$1\"; exec qrencode -o \"$1\" -t PNG -l M -m 1 -s 6 -- \"$2\"", "tomos-qr", qrPath, match[0]];
        qrEncode.running = false;
        qrEncode.running = true;
    }

    function clearSecret(): void {
        enrollOutput = "";
        qrSource = "";
        message = "";
    }

    Component.onCompleted: {
        refresh();
        wallpaperScan.running = true;
    }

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
                onClicked: root.askSwitch("ly")
            }

            TextButton {
                type: TextButton.Text
                text: Tr.tr("Use TDM")
                disabled: root.busy || root.current === "tdm"
                onClicked: root.askSwitch("tdm")
            }
        }

        // The switch restarts the unit display-manager.service points at, and
        // that unit is this session. Saying so before the click is the whole
        // point: applying it now is what logs the user out.
        ColumnLayout {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.padding.medium
            spacing: Tokens.spacing.extraSmall / 2
            visible: root.confirmSwitch.length > 0

            StyledText {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.body.small
                text: Tr.tr("Switching to %1 ends this session now, the way logging out does. It also applies at the next boot.").arg(root.confirmSwitch === "tdm" ? "TDM" : "ly")
            }

            RowLayout {
                spacing: Tokens.spacing.extraSmall

                TextButton {
                    type: TextButton.Filled
                    text: Tr.tr("Switch now")
                    onClicked: root.doSwitch()
                }

                TextButton {
                    type: TextButton.Text
                    text: Tr.tr("Cancel")
                    onClicked: root.confirmSwitch = ""
                }
            }
        }

        // --- TDM appearance, only while TDM is the login screen -----------------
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
            text: Tr.tr("Applies to the next sign-in.")
        }

        // What those two settings add up to, drawn with the greeter's own
        // palette so the choice is not a guess until the next logout.
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 80
            visible: root.tdmActive
            radius: Tokens.rounding.large
            clip: true
            color: root.palette.bg

            Image {
                anchors.fill: parent
                source: root.background.length > 0 ? "file://" + root.background : ""
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                cache: false
                visible: status === Image.Ready
            }

            Rectangle {
                anchors.fill: parent
                gradient: Gradient {
                    GradientStop {
                        position: 0
                        color: root.shade(root.palette.bg, 0.30)
                    }

                    GradientStop {
                        position: 1
                        color: root.shade(root.palette.bg, 0.70)
                    }
                }
            }

            Column {
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.margins: Tokens.padding.medium
                spacing: 0

                StyledText {
                    text: "TOM OS"
                    color: root.palette.accent
                    font: Tokens.font.title.small
                }

                StyledText {
                    text: Tr.tr("The login screen with these settings")
                    color: root.palette.muted
                    font: Tokens.font.body.small
                }
            }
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
                text: root.backgroundDraft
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

            // A path is easy to mistype and hard to picture, so the wallpapers
            // the image ships are one click away instead.
            Flow {
                Layout.fillWidth: true
                Layout.topMargin: Tokens.spacing.extraSmall
                spacing: Tokens.spacing.extraSmall

                Repeater {
                    model: root.wallpapers

                    Rectangle {
                        required property string modelData

                        readonly property bool picked: root.backgroundDraft === modelData

                        width: 96
                        height: 54
                        radius: Tokens.rounding.medium
                        color: Colours.tPalette.m3surfaceContainer
                        border.width: picked ? 2 : 0
                        border.color: Colours.palette.m3primary
                        clip: true

                        Image {
                            anchors.fill: parent
                            anchors.margins: parent.picked ? 2 : 0
                            source: "file://" + modelData
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            sourceSize.width: 192
                            sourceSize.height: 108
                        }

                        StateLayer {
                            onClicked: root.backgroundDraft = modelData
                        }
                    }
                }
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

        // --- TDM display and accessibility -------------------------------------
        StyledText {
            Layout.topMargin: Tokens.padding.largeIncreased
            visible: root.tdmActive
            text: Tr.tr("TDM display")
            font: Tokens.font.title.small
        }

        RowLayout {
            visible: root.tdmActive
            spacing: Tokens.spacing.extraSmall

            StyledText {
                Layout.rightMargin: Tokens.padding.small
                text: Tr.tr("Size")
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.body.small
            }

            Repeater {
                model: root.scaleChoices

                TextButton {
                    required property var modelData

                    type: root.dmScale === modelData.value ? TextButton.Filled : TextButton.Text
                    text: modelData.label
                    disabled: root.busy
                    onClicked: root.setScale(modelData.value)
                }
            }
        }

        RowLayout {
            visible: root.tdmActive
            Layout.fillWidth: true
            spacing: Tokens.spacing.extraSmall

            StyledText {
                Layout.rightMargin: Tokens.padding.small
                text: Tr.tr("Keyboard")
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.body.small
            }

            StyledTextField {
                id: layoutField

                Layout.fillWidth: true
                placeholderText: Tr.tr("us, or us:intl")
                text: root.keyboardLayout
                onTextEdited: root.keyboardDraft = text
            }

            TextButton {
                type: TextButton.Text
                text: Tr.tr("Apply")
                disabled: root.busy || root.keyboardDraft.length === 0 || root.keyboardDraft === root.keyboardLayout
                onClicked: root.setKeyboardLayout(root.keyboardDraft)
            }

            TextButton {
                type: TextButton.Text
                text: Tr.tr("System default")
                disabled: root.busy || root.keyboardLayout.length === 0
                onClicked: root.setKeyboardLayout("default")
            }
        }

        RowLayout {
            visible: root.tdmActive
            spacing: Tokens.spacing.extraSmall

            StyledText {
                Layout.rightMargin: Tokens.padding.small
                text: Tr.tr("Blank after")
                color: Colours.palette.m3onSurfaceVariant
                font: Tokens.font.body.small
            }

            Repeater {
                model: root.blankChoices

                TextButton {
                    required property var modelData

                    type: root.blankAfter === modelData.value ? TextButton.Filled : TextButton.Text
                    text: modelData.label
                    disabled: root.busy
                    onClicked: root.setBlankAfter(modelData.value)
                }
            }
        }

        RowLayout {
            visible: root.tdmActive
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.extraSmall
            spacing: Tokens.spacing.medium

            Column {
                Layout.fillWidth: true
                spacing: 0

                StyledText {
                    width: parent.width
                    text: Tr.tr("Screen-reader support")
                    font: Tokens.font.body.small
                }

                StyledText {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: Tr.tr("Runs the login screen with the at-spi bridge. Costs start-up time, so it is off by default.")
                    color: Colours.palette.m3outline
                    font: Tokens.font.label.small
                }
            }

            StyledSwitch {
                id: accessibilitySwitch

                disabled: root.busy
                checked: root.accessibility
                onToggled: root.setAccessibility(checked)
            }
        }

        // --- two-factor sign-in -------------------------------------------------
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
            text: Tr.tr("Six-digit code from an authenticator app, asked for after the password.")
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

            TextButton {
                type: TextButton.Text
                text: Tr.tr("Hide")
                visible: root.enrollOutput.length > 0
                onClicked: root.clearSecret()
            }
        }

        // A QR is the one thing a phone can use straight away; the secret is
        // also still printed beside it for apps that can only take a key.
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: Tokens.spacing.extraSmall
            visible: root.tdmActive && root.enrollOutput.length > 0
            spacing: Tokens.spacing.extraSmall

            Image {
                Layout.preferredWidth: 132
                Layout.preferredHeight: 132
                visible: root.qrSource.length > 0
                source: root.qrSource
                sourceSize.width: 264
                sourceSize.height: 264
                fillMode: Image.PreserveAspectFit
                smooth: false
                cache: false
            }

            TextEdit {
                Layout.fillWidth: true
                // The enrollment text is long and the card has a fixed place in
                // the page; cap the row so the QR and the buttons stay on screen.
                Layout.maximumHeight: 132
                clip: true
                readOnly: true
                selectByMouse: true
                wrapMode: TextEdit.WrapAnywhere
                color: Colours.palette.m3onSurface
                selectionColor: Colours.palette.m3primary
                font.family: "monospace"
                font.pixelSize: Tokens.font.body.small.pixelSize
                text: root.enrollOutput
            }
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
            root.message = exitCode === 0 ? Tr.tr("The login screen is now %1. This session ends with it.").arg(root.current === "tdm" ? "TDM" : "ly") : Tr.tr("The login screen was not changed.");
            root.refresh();
        }
    }

    // One grep for the keys the card shows, parsed the same way the comment at
    // the top of greeter.conf describes them: `key = value` lines.
    Process {
        id: conf

        command: ["sh", "-c", "grep -E '^[[:space:]]*(theme|background|accessibility|scale|keyboard_layout|blank_after)[[:space:]]*=' /etc/tdm/greeter.conf 2>/dev/null || true"]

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
                        if (root.backgroundDraft.length === 0 || root.backgroundDraft === root.appliedBackground)
                            root.backgroundDraft = value;
                        root.appliedBackground = value;
                    } else if (key === "accessibility")
                        root.accessibility = ["1", "true", "yes", "on"].includes(value.toLowerCase());
                    else if (key === "scale")
                        root.dmScale = value;
                    else if (key === "keyboard_layout") {
                        root.keyboardLayout = value;
                        if (root.keyboardDraft.length === 0)
                            root.keyboardDraft = value;
                    } else if (key === "blank_after")
                        root.blankAfter = parseInt(value, 10) || 0;
                }
                accessibilitySwitch.checked = root.accessibility;
            }
        }
    }

    // The images the greeter can show: whatever is in the wallpaper directory.
    Process {
        id: wallpaperScan

        command: ["sh", "-c", "ls -1 /usr/share/backgrounds/tomos 2>/dev/null || true"]

        stdout: StdioCollector {
            onStreamFinished: root.wallpapers = text.split("\n").filter(name => /\.(png|jpe?g|webp)$/i.test(name)).map(name => root.wallpaperDir + "/" + name)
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
                root.twofaStatus = lines.slice(0, 3).join("\n");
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
            onStreamFinished: {
                root.enrollOutput = text.trim();
                root.showQr();
            }
        }

        onExited: (exitCode, exitStatus) => {
            root.busy = false;
            root.message = exitCode === 0 ? Tr.tr("Scan the code, or enter the key, in your authenticator app.") : Tr.tr("2FA setup failed.");
            root.readSettings();
        }
    }

    Process {
        id: qrEncode

        command: []

        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) {
                root.qrSource = "";
                return;
            }
            root.qrStamp += 1;
            root.qrSource = "file://" + root.qrPath + "?v=" + root.qrStamp;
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
