// tomos :: Elevation compatibility shim
//
// Qt 6.11 gave RectangularShadow per-corner radii (topLeftRadius and friends);
// the shell's EffectElevation sets them and 26.04 ships Qt 6.10, so this
// replacement accepts the properties and falls back to the single radius the
// installed Qt understands. It is installed as components/effects/Elevation.qml
// only when the image's Qt is older than 6.11.

import QtQuick
import QtQuick.Effects
import qs.components
import qs.services

RectangularShadow {
    property int level
    property real dp: [0, 1, 3, 6, 8, 12][level]

    // accepted for source compatibility with Qt 6.11 callers; Qt 6.10 can only
    // draw one radius, which the caller sets through `radius`
    property real topLeftRadius: 0
    property real topRightRadius: 0
    property real bottomLeftRadius: 0
    property real bottomRightRadius: 0

    color: Qt.alpha(Colours.palette.m3shadow, 0.7)
    blur: (dp * 5) ** 0.7
    spread: -dp * 0.3 + (dp * 0.1) ** 2
    offset.y: dp / 2

    Behavior on dp {
        Anim {
            type: Anim.SlowEffects
        }
    }
}
