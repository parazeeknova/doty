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
    property bool shown: true
    property string groupKey: ""
    property int maxVisible: 7
    property int thumbnailSize: 86
    property int revealDuration: 130
    property int closeDuration: 95
    property real slideOffset: 48
    property real radius: 620
    property real reach: height * 0.43

    signal choiceClicked(int index)
    signal stepped(int direction)

    readonly property real selectedScale: 1.20
    readonly property real regularScale: 0.94
    readonly property real tileGap: 8
    readonly property int visibleCount: Math.min(maxVisible, choices.length, 2 * sideSlots + 1)
    readonly property int centerSlot: Math.floor((visibleCount - 1) / 2)
    readonly property real tileHeight: thumbnailSize + 24
    readonly property real regularStep: tileHeight * regularScale + tileGap
    readonly property real selectedStep: tileHeight * (selectedScale + regularScale) / 2 + tileGap
    readonly property real availableReach: Math.max(0, Math.min(reach, centerY - tileHeight * regularScale / 2 - 18, height - centerY - tileHeight * regularScale / 2 - 4))
    readonly property int sideSlots: Math.max(0, 1 + Math.floor((availableReach - selectedStep) / regularStep))
    readonly property var visiblePalettes: {
        if (!shown || visibleCount === 0)
            return [];
        const offsets = Array.from({
            length: visibleCount
        }, (_, slot) => slot - centerSlot);
        return offsets.sort((a, b) => Math.abs(a) - Math.abs(b)).map(offset => choices[currentIndex + offset]).filter(choice => choice !== undefined).map(choice => choice.palette);
    }

    visible: shown || opacity > 0
    opacity: shown ? 1 : 0
    transform: Translate {
        x: -arc.slideOffset * (1 - arc.opacity)
    }

    Behavior on opacity {
        NumberAnimation {
            duration: arc.shown ? arc.revealDuration : arc.closeDuration
            easing.type: arc.shown ? Easing.OutCubic : Easing.InCubic
        }
    }

    function curveX(dy) {
        return Math.sqrt(radius * radius - dy * dy) - radius;
    }

    function offsetY(offset) {
        return Math.sign(offset) * (selectedStep + (Math.abs(offset) - 1) * regularStep);
    }

    onGroupKeyChanged: {
        if (shown)
            groupIntro.restart();
    }

    NumberAnimation {
        id: groupIntro
        target: cards
        property: "opacity"
        from: 0.42
        to: 1
        duration: 230
        easing.type: Easing.OutCubic
    }

    Item {
        id: cards

        anchors.fill: parent

        Text {
            visible: arc.visibleCount > 0
            readonly property int firstSlot: -Math.min(arc.centerSlot, arc.currentIndex)
            readonly property real firstOffset: arc.offsetY(firstSlot)
            x: arc.curveX(firstOffset)
            y: arc.centerY + firstOffset - arc.tileHeight * (firstSlot === 0 ? arc.selectedScale : arc.regularScale) / 2 - height - 5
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
            model: arc.choices.length

            delegate: Item {
                id: option

                required property int index
                readonly property int lastSlot: arc.visibleCount - 1 - arc.centerSlot
                readonly property int offset: index - arc.currentIndex
                readonly property bool onTrack: offset >= -arc.centerSlot && offset <= lastSlot
                readonly property var choice: arc.choices[index]
                readonly property bool selected: offset === 0
                readonly property real dy: arc.offsetY(Math.max(-arc.centerSlot - 1, Math.min(offset, lastSlot + 1)))
                readonly property string preview: onTrack && choice ? arc.previews.pathFor(choice.palette) : ""

                x: arc.curveX(Math.max(-arc.radius, Math.min(arc.radius, dy)))
                y: arc.centerY + dy - height / 2
                width: arc.width
                height: arc.tileHeight
                visible: onTrack || opacity > 0
                opacity: !onTrack ? 0 : selected || mouse.containsMouse ? 1 : Math.max(0.6, 0.94 - Math.abs(offset) * 0.075)
                scale: selected ? arc.selectedScale : arc.regularScale
                z: selected ? 1 : 0

                Behavior on x {
                    NumberAnimation {
                        duration: 190
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on y {
                    enabled: Math.abs(targetValue - option.y) < arc.tileHeight * 2
                    NumberAnimation {
                        duration: 190
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on opacity {
                    NumberAnimation {
                        duration: 170
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on scale {
                    NumberAnimation {
                        duration: 190
                        easing.type: Easing.OutCubic
                    }
                }

                Accessible.role: Accessible.ListItem
                Accessible.name: choice?.label ?? ""
                Accessible.selected: selected
                Accessible.onPressAction: arc.choiceClicked(index)

                Rectangle {
                    id: thumb

                    anchors.top: parent.top
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: arc.thumbnailSize
                    height: width
                    color: arc.background
                    clip: true

                    PreviewImage {
                        anchors.fill: parent
                        source: option.preview === "" ? "" : "file://" + option.preview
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
                    enabled: option.onTrack && arc.shown
                    onClicked: arc.choiceClicked(option.index)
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
}
