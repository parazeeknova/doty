pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls.Basic as Controls

Controls.Slider {
    id: slider

    required property int strength
    required property color backgroundColor
    required property color accent
    signal strengthMoved(int value)

    implicitWidth: 24
    implicitHeight: 148
    padding: 0
    orientation: Qt.Vertical
    from: 0
    to: 100
    stepSize: 1
    value: strength
    focusPolicy: Qt.NoFocus
    Accessible.name: "Wallpaper style strength"
    onMoved: strengthMoved(value)

    background: Rectangle {
        color: slider.backgroundColor
        border.color: Qt.rgba(slider.accent.r, slider.accent.g, slider.accent.b, 0.42)
        border.width: 1

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 1
            height: (parent.height - 2) * slider.position
            color: slider.accent
        }
    }

    handle: Item {
        width: 0
        height: 0
    }
}
