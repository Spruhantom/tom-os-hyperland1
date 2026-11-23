// tomos :: indicator group for the DoubleSpinBox compatibility type
//
// QtQuick.Controls declares SpinBox's up/down as objects with an `indicator`
// property, which lets StyledSpinBox write `down.indicator: IconButton { ... }`.
// The type has to exist for that assignment to resolve statically, so the
// compatibility type uses this declared group instead of a bare QtObject.

import QtQuick

QtObject {
    id: group

    property Item indicator: null
    property Item target: null
    property bool anchorLeft: false

    onIndicatorChanged: {
        if (!indicator || !target)
            return;
        indicator.parent = target;
        indicator.anchors.verticalCenter = Qt.binding(() => target.verticalCenter);
        if (anchorLeft)
            indicator.anchors.left = Qt.binding(() => target.left);
    }
}
