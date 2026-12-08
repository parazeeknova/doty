pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: arc

    required property var choices
    required property int currentIndex
    required property string label
    required property color accent
    required property color foreground
    required property color background
    required property bool active
    required property real centerY
    required property var previews
    property int maxVisible: 7
    property real radius: 620
    property real reach: height * 0.43

    signal choiceClicked(int index)
    signal stepped(int direction)

    readonly property int visibleCount: Math.min(maxVisible, choices.length, 2 * Math.floor(availableReach / (tileHeight + 6)) + 1)
    readonly property int centerSlot: Math.floor((visibleCount - 1) / 2)
    readonly property real tileHeight: 48
    readonly property real availableReach: Math.max(0, Math.min(reach, centerY - 41, height - centerY - 28))
    readonly property var visiblePalettes: {
        if (!visible || visibleCount === 0)
            return [];
        const offsets = Array.from({
            length: visibleCount
        }, (_, slot) => slot - centerSlot);
        return offsets.sort((a, b) => Math.abs(a) - Math.abs(b)).map(offset => choices[indexAt(offset)].palette);
    }

    function indexAt(offset) {
        return (currentIndex + offset + choices.length) % choices.length;
    }

    function curveX(dy) {
        return Math.sqrt(radius * radius - dy * dy) - radius;
    }

    function offsetY(offset) {
        const slots = offset < 0 ? centerSlot : visibleCount - 1 - centerSlot;
        return offset * availableReach / Math.max(1, slots);
    }

    Text {
        visible: arc.visibleCount > 0
        readonly property real firstOffset: arc.offsetY(-arc.centerSlot)
        x: arc.curveX(firstOffset) + 4
        y: arc.centerY + firstOffset - arc.tileHeight / 2 - height - 5
        text: arc.label
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 9
        font.letterSpacing: 1
        color: arc.active ? arc.accent : arc.foreground
        opacity: arc.active ? 1 : 0.75
    }

    Repeater {
        model: arc.visibleCount

        delegate: Rectangle {
            id: option

            required property int index
            readonly property int offset: index - arc.centerSlot
            readonly property int choiceIndex: arc.indexAt(offset)
            readonly property var choice: arc.choices[choiceIndex]
            readonly property bool selected: offset === 0
            readonly property real dy: arc.offsetY(offset)
            readonly property string preview: choice ? arc.previews.pathFor(choice.palette) : ""

            x: arc.curveX(dy)
            y: arc.centerY + dy - height / 2
            width: arc.width
            height: arc.tileHeight
            radius: 5
            opacity: selected || mouse.containsMouse ? 1 : Math.max(0.6, 0.94 - Math.abs(offset) * 0.075)
            color: arc.background
            border.width: selected && arc.active ? 2 : 1
            border.color: selected || mouse.containsMouse ? arc.accent : Qt.rgba(arc.foreground.r, arc.foreground.g, arc.foreground.b, 0.16)

            Accessible.role: Accessible.ListItem
            Accessible.name: choice?.label ?? ""
            Accessible.selected: selected
            Accessible.onPressAction: arc.choiceClicked(choiceIndex)

            Image {
                id: thumb

                anchors.left: parent.left
                anchors.leftMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                width: 68
                height: 40
                source: option.preview === "" ? "" : "file://" + option.preview
                asynchronous: true
                fillMode: Image.PreserveAspectCrop
            }

            Rectangle {
                anchors.fill: thumb
                visible: thumb.status !== Image.Ready
                color: Qt.rgba(arc.foreground.r, arc.foreground.g, arc.foreground.b, 0.08)
            }

            Text {
                anchors.left: thumb.right
                anchors.leftMargin: 7
                anchors.right: parent.right
                anchors.rightMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                text: option.choice?.label ?? ""
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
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
