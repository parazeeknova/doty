import QtQuick
import QtQuick.Controls.Basic as Controls
import QtQuick.Layouts

FocusScope {
    id: row

    required property string label
    property string icon: ""
    required property string choice
    required property color foreground
    required property color accent
    required property color line
    required property color selectedFill
    property bool selected: false
    property bool canStep: true
    property bool keyboardFocus: true
    signal stepped(int direction)

    implicitHeight: 18
    activeFocusOnTab: keyboardFocus && canStep
    Accessible.role: Accessible.SpinBox
    Accessible.name: label
    Accessible.description: choice

    Keys.onLeftPressed: if (canStep)
        stepped(-1)
    Keys.onRightPressed: if (canStep)
        stepped(1)

    Rectangle {
        anchors.fill: parent
        color: row.selected || row.activeFocus ? row.selectedFill : "transparent"
        border.width: 1
        border.color: row.activeFocus ? row.accent : row.line
    }

    RowLayout {
        anchors.fill: parent
        spacing: 3

        Text {
            Layout.leftMargin: 5
            Layout.preferredWidth: row.icon !== "" ? 58 : 46
            text: row.icon !== "" ? (row.icon + " " + row.label) : row.label
            color: row.accent
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 9
            verticalAlignment: Text.AlignVCenter
        }

        Arrow {
            direction: -1
        }

        Text {
            Layout.fillWidth: true
            text: row.choice
            color: row.foreground
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 9
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
        }

        Arrow {
            direction: 1
        }
    }

    component Arrow: Controls.Button {
        id: arrow
        required property int direction
        Layout.preferredWidth: 17
        Layout.fillHeight: true
        padding: 0
        text: direction < 0 ? "‹" : "›"
        enabled: row.canStep
        focusPolicy: Qt.NoFocus
        hoverEnabled: true
        autoRepeat: true
        autoRepeatDelay: 360
        autoRepeatInterval: 95
        onClicked: row.stepped(direction)

        background: Rectangle {
            color: arrow.hovered || arrow.down ? row.selectedFill : "transparent"
        }

        contentItem: Text {
            text: arrow.text
            color: row.accent
            opacity: arrow.enabled ? 1 : 0.35
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 13
            verticalAlignment: Text.AlignVCenter
            horizontalAlignment: Text.AlignHCenter
        }
    }

    WheelHandler {
        enabled: row.canStep
        onWheel: event => {
            if (event.angleDelta.y !== 0) {
                row.stepped(event.angleDelta.y > 0 ? -1 : 1);
                event.accepted = true;
            }
        }
    }
}
