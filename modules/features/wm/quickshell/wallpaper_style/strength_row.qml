import QtQuick
import QtQuick.Controls.Basic as Controls
import QtQuick.Layouts

RowLayout {
    id: row

    required property int strength
    required property color foreground
    required property color accent
    required property color line
    property bool keyboardFocus: true
    property bool selected: false
    property string icon: ""
    signal strengthMoved(int value)

    implicitHeight: 18
    spacing: 5

    Text {
        Layout.leftMargin: 5
        text: row.icon !== "" ? (row.icon + " Strength") : "Strength"
        color: row.selected || slider.visualFocus ? row.accent : row.foreground
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 9
    }

    Controls.Slider {
        id: slider

        Layout.fillWidth: true
        Layout.preferredHeight: 18
        padding: 0
        from: 0
        to: 100
        stepSize: 1
        value: row.strength
        focusPolicy: row.keyboardFocus ? Qt.StrongFocus : Qt.NoFocus
        Accessible.name: "Wallpaper style strength"
        onMoved: row.strengthMoved(value)

        background: Rectangle {
            x: slider.leftPadding
            y: (slider.height - height) / 2
            width: slider.availableWidth
            height: 4
            color: row.line
            border.width: slider.visualFocus ? 1 : 0
            border.color: row.accent

            Rectangle {
                width: slider.visualPosition * parent.width
                height: parent.height
                color: row.accent
            }
        }

        handle: Rectangle {
            x: slider.leftPadding + slider.visualPosition * (slider.availableWidth - width)
            y: (slider.height - height) / 2
            width: 3
            height: 9
            color: row.foreground
        }
    }

    Text {
        Layout.preferredWidth: 28
        Layout.rightMargin: 3
        text: row.strength + "%"
        color: row.foreground
        horizontalAlignment: Text.AlignRight
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 9
    }
}
