import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

Button {
    id: button

    property string detail: ""
    property string trailingMark: ""
    property bool selected: false
    property bool row: false

    font.family: "FiraCode Nerd Font"
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    padding: 2
    leftPadding: button.row ? 3 : 5
    rightPadding: button.row ? 3 : 5
    implicitHeight: button.row ? 16 : 18
    Accessible.name: detail ? text + ", " + detail : text
    Keys.onReturnPressed: clicked()
    Keys.onEnterPressed: clicked()

    background: Rectangle {
        color: button.selected || button.down ? Colors.highlight : button.hovered ? Colors.line : "transparent"
        border.width: button.visualFocus || !button.row ? 1 : 0
        border.color: button.visualFocus ? Colors.accent : Colors.line
        opacity: button.enabled ? 1 : 0.45
    }

    contentItem: RowLayout {
        spacing: 5
        opacity: button.enabled ? 1 : 0.55

        Caption {
            Layout.fillWidth: true
            text: button.text
            horizontalAlignment: button.row ? Text.AlignLeft : Text.AlignHCenter
            elide: Text.ElideRight
        }

        Caption {
            visible: button.detail !== ""
            text: button.detail
            color: Colors.muted
        }

        Caption {
            visible: button.trailingMark !== ""
            Layout.preferredWidth: 8
            horizontalAlignment: Text.AlignHCenter
            text: button.trailingMark
        }
    }
}
