pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls.Basic as Controls

Column {
    id: strengthSlider

    required property int strength
    required property color foreground
    required property color accent
    signal strengthMoved(int value)

    width: 46
    spacing: 6

    Controls.Slider {
        id: slider

        anchors.horizontalCenter: parent.horizontalCenter
        width: 26
        height: 140
        padding: 0
        orientation: Qt.Vertical
        from: 0
        to: 100
        stepSize: 1
        value: strengthSlider.strength
        focusPolicy: Qt.NoFocus
        Accessible.name: "Wallpaper style strength"
        onMoved: strengthSlider.strengthMoved(value)

        background: Rectangle {
            x: (slider.width - width) / 2
            width: 3
            height: slider.availableHeight
            color: Qt.rgba(strengthSlider.foreground.r, strengthSlider.foreground.g, strengthSlider.foreground.b, 0.22)

            Rectangle {
                y: slider.visualPosition * parent.height
                width: parent.width
                height: parent.height - y
                color: strengthSlider.accent
            }
        }

        handle: Rectangle {
            x: (slider.width - width) / 2
            y: slider.visualPosition * (slider.availableHeight - height)
            width: 12
            height: 3
            color: strengthSlider.foreground
        }
    }

    Text {
        width: parent.width
        text: strengthSlider.strength + "%"
        color: strengthSlider.accent
        horizontalAlignment: Text.AlignHCenter
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 10
    }

    Text {
        width: parent.width
        text: "Strength"
        color: strengthSlider.foreground
        horizontalAlignment: Text.AlignHCenter
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 8
    }
}
