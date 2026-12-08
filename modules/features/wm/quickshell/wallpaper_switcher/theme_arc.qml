pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: arc

    required property var choices
    required property int currentIndex
    required property string label
    required property color accent
    required property color foreground
    required property bool active
    property real spacing: 40
    property real curvature: 7
    signal choiceClicked(int index)
    signal stepped(int direction)

    readonly property int visibleCount: Math.min(5, choices.length)
    readonly property int centerSlot: Math.floor((visibleCount - 1) / 2)

    implicitHeight: spacing * 5 + 26

    Text {
        x: -arc.curvature * arc.centerSlot * arc.centerSlot
        y: parent.height / 2 - (arc.centerSlot + 0.8) * arc.spacing
        text: arc.label
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 9
        color: arc.active ? arc.accent : arc.foreground
        opacity: arc.active ? 0.9 : 0.6
    }

    Repeater {
        model: arc.visibleCount

        delegate: Item {
            id: option

            required property int index
            readonly property int offset: index - arc.centerSlot
            readonly property int choiceIndex: (arc.currentIndex + offset + arc.choices.length) % arc.choices.length
            readonly property bool selected: offset === 0
            readonly property int distance: Math.abs(offset)

            x: -arc.curvature * offset * offset
            y: arc.height / 2 + arc.spacing * offset - height / 2
            width: arc.width
            height: 24
            opacity: selected || mouse.containsMouse ? 1 : 0.75 - distance * 0.13

            Accessible.role: Accessible.ListItem
            Accessible.name: arc.choices[choiceIndex] ?? ""
            Accessible.selected: selected
            Accessible.onPressAction: arc.choiceClicked(choiceIndex)

            Rectangle {
                anchors.fill: parent
                visible: option.selected || mouse.containsMouse
                color: Qt.rgba(arc.accent.r, arc.accent.g, arc.accent.b, option.selected && arc.active ? 0.18 : 0.08)
            }

            Rectangle {
                width: 2
                height: parent.height
                visible: option.selected
                color: arc.accent
                opacity: arc.active ? 1 : 0.55
            }

            Text {
                anchors.fill: parent
                anchors.leftMargin: 7
                anchors.rightMargin: 4
                text: arc.choices[option.choiceIndex] ?? ""
                elide: Text.ElideRight
                verticalAlignment: Text.AlignVCenter
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 10
                font.bold: option.selected
                color: option.selected && arc.active ? arc.accent : arc.foreground
            }

            MouseArea {
                id: mouse

                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: arc.choiceClicked(option.choiceIndex)
                onWheel: event => {
                    if (event.angleDelta.y !== 0) {
                        arc.stepped(event.angleDelta.y > 0 ? -1 : 1);
                        event.accepted = true;
                    }
                }
            }
        }
    }
}
