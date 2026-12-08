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
    property int thumbnailSize: 86
    property int revealDuration: 180
    property real radius: 620
    property real reach: height * 0.43

    signal choiceClicked(int index)
    signal stepped(int direction)

    readonly property int visibleCount: Math.min(maxVisible, choices.length, 2 * Math.floor(availableReach / (tileHeight + 6)) + 1)
    readonly property int centerSlot: Math.floor((visibleCount - 1) / 2)
    readonly property real tileHeight: thumbnailSize + 24
    readonly property real availableReach: Math.max(0, Math.min(reach, centerY - tileHeight / 2 - 18, height - centerY - tileHeight / 2 - 4))
    readonly property var visiblePalettes: {
        if (!visible || visibleCount === 0)
            return [];
        const offsets = Array.from({
            length: visibleCount
        }, (_, slot) => slot - centerSlot);
        return offsets.sort((a, b) => Math.abs(a) - Math.abs(b)).map(offset => choices[indexAt(offset)].palette);
    }

    opacity: visible ? 1 : 0
    transform: Translate {
        x: -24 * (1 - arc.opacity)
    }

    Behavior on opacity {
        NumberAnimation {
            duration: arc.revealDuration
            easing.type: Easing.OutCubic
        }
    }

    function indexAt(offset) {
        return (currentIndex + offset + choices.length) % choices.length;
    }

    function curveX(dy) {
        return Math.sqrt(radius * radius - dy * dy) - radius;
    }

    function offsetY(offset) {
        const slots = offset < 0 ? centerSlot : visibleCount - 1 - centerSlot;
        return offset * Math.min(tileHeight + 14, availableReach / Math.max(1, slots));
    }

    Text {
        visible: arc.visibleCount > 0
        readonly property real firstOffset: arc.offsetY(-arc.centerSlot)
        x: arc.curveX(firstOffset)
        y: arc.centerY + firstOffset - arc.tileHeight / 2 - height - 5
        width: arc.width
        text: arc.label
        horizontalAlignment: Text.AlignHCenter
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 9
        font.letterSpacing: 1
        color: arc.active ? arc.accent : arc.foreground
        opacity: arc.active ? 1 : 0.75
    }

    Repeater {
        model: arc.visibleCount

        delegate: Item {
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
            opacity: selected || mouse.containsMouse ? 1 : Math.max(0.6, 0.94 - Math.abs(offset) * 0.075)

            Accessible.role: Accessible.ListItem
            Accessible.name: choice?.label ?? ""
            Accessible.selected: selected
            Accessible.onPressAction: arc.choiceClicked(choiceIndex)

            Rectangle {
                id: thumb

                anchors.top: parent.top
                anchors.horizontalCenter: parent.horizontalCenter
                width: arc.thumbnailSize
                height: width
                color: arc.background
                clip: true

                Image {
                    anchors.fill: parent
                    source: option.preview === "" ? "" : "file://" + option.preview
                    asynchronous: true
                    fillMode: Image.PreserveAspectCrop
                }

                Rectangle {
                    anchors.fill: parent
                    color: "transparent"
                    border.width: option.selected ? 3 : mouse.containsMouse ? 1 : 0
                    border.color: arc.accent
                    opacity: arc.active || mouse.containsMouse ? 1 : 0.55
                }
            }

            Text {
                anchors.top: thumb.bottom
                anchors.topMargin: 3
                anchors.left: parent.left
                anchors.right: parent.right
                text: option.choice?.label ?? ""
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 9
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
