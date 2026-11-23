// tomos :: DoubleSpinBox compatibility type
//
// Qt 6.11 added DoubleSpinBox to QtQuick.Controls; 26.04 ships Qt 6.10, so
// Caelestia's StyledSpinBox (which subclasses that type) would fail to load.
// This file is installed next to it as components/controls/DoubleSpinBox.qml,
// where the implicit directory import picks it up, and implements the part of
// the Qt 6.11 API StyledSpinBox uses.

import QtQuick
import QtQuick.Templates

Control {
    id: root

    property real from: 0
    property real to: 99.99
    property real value: 0
    property real stepSize: 1
    property int decimals: 2
    property bool editable: true
    property var validator: null

    signal valueModified()

    // SpinBox exposes up/down as indicator groups; StyledSpinBox replaces both
    // indicators and sizes the control from their implicit sizes.
    property SpinBoxIndicator down: SpinBoxIndicator {
        target: root
        anchorLeft: true
    }

    property SpinBoxIndicator up: SpinBoxIndicator {
        target: root
    }

    function textFromValue(value: real, locale): string {
        return Number(value).toFixed(root.decimals);
    }

    function valueFromText(text: string): real {
        const parsed = Number(String(text).replace(",", "."));
        return isNaN(parsed) ? root.value : parsed;
    }
}
