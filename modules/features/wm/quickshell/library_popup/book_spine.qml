import QtQuick

// One clickable spine on the shelf. Hover (or keyboard current) pulls the
// book out of the shelf by 12px, the gloss hover gesture. When its book is
// open in the overlay the spine itself hides, leaving the gap it came from.
Item {
    id: root

    required property var book
    required property var look
    required property var themeObj
    property bool hiddenOnShelf: false
    property bool kbCurrent: false
    // Vertical shelf: pull out to the right, away from the plank on the
    // left, instead of lifting up. flipText counter-rotates the face text.
    property bool verticalMode: false
    property bool flipText: false
    readonly property bool lifted: (mouse.containsMouse || kbCurrent) && !hiddenOnShelf

    signal clicked

    width: look.w
    // Hovered/selected: the spine grows longer so the full title fits.
    height: look.h + (lifted ? 44 : 0)

    Behavior on height {
        NumberAnimation {
            duration: 240
            easing.type: Easing.OutCubic
        }
    }

    Item {
        id: inner
        anchors.fill: parent
        x: root.verticalMode && root.lifted ? 12 : 0
        y: !root.verticalMode && root.lifted ? -12 : 0

        Behavior on x {
            NumberAnimation {
                duration: 220
                easing.type: Easing.OutCubic
            }
        }

        Behavior on y {
            NumberAnimation {
                duration: 220
                easing.type: Easing.OutCubic
            }
        }

        // Contact shadow on the plank, tight and directional.
        Rectangle {
            x: 3
            y: root.height - 1
            width: root.width - 2
            height: 2
            color: Qt.rgba(0, 0, 0, 0.35)
            opacity: root.lifted ? 0.55 : 1
        }

        SpineFace {
            anchors.fill: parent
            book: root.book
            look: root.look
            themeObj: root.themeObj
            flipText: root.flipText
            revealed: root.lifted
            opacity: root.hiddenOnShelf ? 0 : 1

            Behavior on opacity {
                NumberAnimation {
                    duration: 120
                }
            }
        }

        Rectangle {
            anchors.fill: parent
            radius: 2
            color: "#ffffff"
            opacity: mouse.containsMouse && !root.hiddenOnShelf ? 0.06 : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: 150
                }
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        anchors.margins: -2
        visible: root.kbCurrent && !root.hiddenOnShelf
        color: "transparent"
        border.width: 1
        border.color: root.themeObj.accent
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.hiddenOnShelf ? Qt.ArrowCursor : Qt.PointingHandCursor
        onClicked: if (!root.hiddenOnShelf)
            root.clicked()
    }
}
