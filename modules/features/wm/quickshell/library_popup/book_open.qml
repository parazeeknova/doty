import QtQuick
import "look.js" as Look

// The taken-down book. Choreography ports gloss BookOpen.tsx keyframes:
// the spine pulls out of the shelf, flies to centre turning through a
// squashed edge-on angle (orthographic Rotation transform, width follows
// cos(angle)) while its face crossfades spine -> front cover, then the
// cover hinges open around its left edge to reveal the first page.
// Closing reverses the flight back into the gap it came from.
Item {
    id: root

    required property var themeObj
    property var book: null
    property var look: null
    property bool busy: false
    property bool isOpen: false

    property real flyAngle: 0
    property real flyZ: 0
    property bool vertical: false
    property real spineFaceOpacity: 1
    property real frontFaceOpacity: 0
    property real coverAngle: 0
    property real spreadOpacity: 0
    property real spreadScale: 0.97
    property real detailsOpacity: 0

    readonly property real frontW: Math.max(220, Math.min(330, root.width * 0.42, root.height * 0.8 * 1.42))
    readonly property real frontH: frontW / 1.42
    readonly property real spreadW: Math.max(340, Math.min(560, root.width * 0.74, root.height * 0.86 / 0.6))
    readonly property real spreadH: spreadW * 0.6
    readonly property string ink: look ? (look.style === "foil" ? "#ecd391" : look.fg) : "#f6efe2"

    signal readRequested(var book)
    signal closed

    function frontX() {
        return (root.width - frontW) / 2;
    }
    function frontY() {
        return (root.height - frontH) / 2;
    }

    function openBook(b, lk, rect) {
        book = b;
        look = lk;
        // A sideways spine (tiling) starts turned 90 degrees and rotates
        // upright during the flight; face geometry is the unrotated rect.
        const zrot = rect.zrot || 0;
        const faceW = zrot ? rect.h : rect.w;
        const faceH = zrot ? rect.w : rect.h;
        const faceX = rect.x + (rect.w - faceW) / 2;
        const faceY = rect.y + (rect.h - faceH) / 2;
        fly.x = faceX;
        fly.y = faceY;
        fly.width = faceW;
        fly.height = faceH;
        flyAngle = 0;
        flyZ = zrot;
        vertical = zrot !== 0;
        spineFaceOpacity = 1;
        frontFaceOpacity = 0;
        coverAngle = 0;
        spreadOpacity = 0;
        spreadScale = 0.97;
        detailsOpacity = 0;
        srcX = faceX;
        srcY = faceY;
        srcW = faceW;
        srcH = faceH;
        srcZ = zrot;
        visible = true;
        isOpen = true;
        busy = true;
        openAnim.restart();
    }

    function closeBook() {
        if (!isOpen || busy)
            return;
        busy = true;
        fly.x = frontX();
        fly.y = frontY();
        fly.width = frontW;
        fly.height = frontH;
        flyZ = 0;
        spineFaceOpacity = 0;
        frontFaceOpacity = 0;
        exitAnim.restart();
    }

    property real srcX: 0
    property real srcY: 0
    property real srcW: 0
    property real srcH: 0
    property real srcZ: 0

    visible: false

    MouseArea {
        anchors.fill: parent
        enabled: root.isOpen && !root.busy
        onClicked: root.closeBook()
    }

    // Opened spread: page under, details, then the hinged cover on top.
    Item {
        id: spread
        width: root.spreadW
        height: root.spreadH
        anchors.centerIn: parent
        opacity: root.spreadOpacity
        scale: root.spreadScale
        transformOrigin: Item.Center

        Rectangle {
            anchors.fill: parent
            color: "#ece3cb"
            radius: 2
            border.width: 1
            border.color: "#b49c72"

            Rectangle {
                anchors.right: parent.right
                width: 5
                height: parent.height
                color: Qt.rgba(0.45, 0.36, 0.2, 0.18)
            }
        }

        // Endpaper revealed on the left page as the cover swings away.
        Item {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: parent.width * 0.44
            opacity: Math.min(1, Math.max(0, (-root.coverAngle - 20) / 120))

            // The rendered first page, when one was extracted.
            Image {
                anchors.fill: parent
                anchors.margins: 14
                visible: root.book && root.book.cover
                source: root.book && root.book.cover ? "file://" + root.book.cover : ""
                fillMode: Image.PreserveAspectFit
                smooth: true
            }

            Column {
                visible: !(root.book && root.book.cover)
                anchors.centerIn: parent
                width: parent.width * 0.72
                spacing: 8

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.book ? root.book.category : ""
                    color: "#8a7c62"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 11
                }

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.book ? root.book.title : ""
                    color: "#4a4234"
                    font.family: "Noto Serif"
                    font.pixelSize: 17
                    wrapMode: Text.Wrap
                }

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    visible: root.book && root.book.author !== ""
                    text: root.book ? root.book.author : ""
                    color: "#7a6c54"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 10
                }
            }
        }

        Item {
            id: details
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.margins: 20
            width: parent.width * 0.44
            opacity: root.detailsOpacity

            Column {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                spacing: 8

                Text {
                    text: root.book ? root.book.category : ""
                    color: "#7a6a4f"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 11
                }

                Text {
                    width: parent.width
                    text: root.book ? root.book.title : ""
                    color: "#26221c"
                    font.family: "Noto Serif"
                    font.pixelSize: 21
                    wrapMode: Text.Wrap
                    maximumLineCount: 4
                }

                Text {
                    visible: root.book && root.book.author !== ""
                    width: parent.width
                    text: root.book ? root.book.author : ""
                    color: "#5a5040"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 12
                    wrapMode: Text.Wrap
                }

                Text {
                    text: root.book ? ((root.book.pages > 0 ? root.book.pages + " pages" : "pages unknown") + " · " + Look.humanSize(root.book.sizeBytes)) : ""
                    color: "#8a7c62"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 11
                }
            }

            Text {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: buttons.top
                anchors.bottomMargin: 10
                text: root.book ? root.book.path : ""
                color: "#9a8a68"
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 9
                elide: Text.ElideLeft
            }

            Row {
                id: buttons
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                spacing: 8

                Rectangle {
                    width: 76
                    height: 26
                    color: root.themeObj.accent

                    Text {
                        anchors.centerIn: parent
                        text: "Read"
                        color: root.themeObj.bg
                        font.family: "FiraCode Nerd Font"
                        font.pixelSize: 12
                        font.bold: true
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.readRequested(root.book);
                            root.closeBook();
                        }
                    }
                }

                Item {
                    width: 76
                    height: 26

                    Text {
                        anchors.centerIn: parent
                        text: "Close"
                        color: closeMouse.containsMouse ? "#26221c" : "#6a5f4a"
                        font.family: "FiraCode Nerd Font"
                        font.pixelSize: 12
                    }

                    MouseArea {
                        id: closeMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.closeBook()
                    }
                }
            }
        }

        Item {
            id: coverPivot
            x: 8
            width: root.spreadW * 0.44
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            transformOrigin: Item.Left
            transform: [
                Rotation {
                    axis.x: 0
                    axis.y: 1
                    axis.z: 0
                    origin.x: 0
                    origin.y: coverPivot.height / 2
                    angle: root.coverAngle
                }
            ]
            opacity: root.coverAngle < -95 ? Math.max(0, 1 - (Math.abs(root.coverAngle) - 95) / 35) : 1

            Rectangle {
                anchors.fill: parent
                color: root.look ? root.look.color : "#5d5a55"
                radius: 2
                border.width: 1
                border.color: Qt.rgba(0, 0, 0, 0.3)

                Image {
                    anchors.fill: parent
                    visible: root.book && root.book.cover
                    source: root.book && root.book.cover ? "file://" + root.book.cover : ""
                    fillMode: Image.PreserveAspectCrop
                    smooth: true
                }

                Rectangle {
                    anchors.fill: parent
                    color: "#000000"
                    opacity: Math.abs(Math.sin(root.coverAngle * Math.PI / 180)) * 0.3
                }

                Text {
                    visible: !(root.book && root.book.cover)
                    x: 16
                    y: 14
                    text: root.book ? root.book.category : ""
                    color: root.ink
                    opacity: 0.8
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 11
                }

                Text {
                    visible: !(root.book && root.book.cover)
                    x: 16
                    y: 58
                    width: parent.width - 32
                    text: root.book ? root.book.title : ""
                    color: root.ink
                    font.family: "Noto Serif"
                    font.pixelSize: 20
                    wrapMode: Text.Wrap
                    maximumLineCount: 5
                }

                Text {
                    visible: !(root.book && root.book.cover)
                    x: 16
                    y: parent.height - 34
                    width: parent.width - 32
                    text: root.book ? root.book.author : ""
                    color: root.ink
                    opacity: 0.85
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 11
                    elide: Text.ElideRight
                }
            }
        }
    }

    // The flying book: spine face at the shelf, front cover at centre.
    Item {
        id: fly
        transformOrigin: Item.Center
        transform: [
            Rotation {
                axis.x: 0
                axis.y: 0
                axis.z: 1
                origin.x: fly.width / 2
                origin.y: fly.height / 2
                angle: root.flyZ
            },
            Rotation {
                axis.x: 0
                axis.y: 1
                axis.z: 0
                origin.x: fly.width / 2
                origin.y: fly.height / 2
                angle: root.flyAngle
            }
        ]

        Loader {
            anchors.fill: parent
            active: root.book !== null && root.look !== null
            opacity: root.spineFaceOpacity
            sourceComponent: Component {
                SpineFace {
                    book: root.book
                    look: root.look
                    themeObj: root.themeObj
                    flipText: root.vertical
                }
            }
        }

        Item {
            anchors.fill: parent
            opacity: root.frontFaceOpacity

            Rectangle {
                anchors.fill: parent
                color: root.look ? root.look.color : "#5d5a55"
                radius: 2
                border.width: 1
                border.color: Qt.rgba(0, 0, 0, 0.3)

                Image {
                    anchors.fill: parent
                    visible: root.book && root.book.cover
                    source: root.book && root.book.cover ? "file://" + root.book.cover : ""
                    fillMode: Image.PreserveAspectCrop
                    smooth: true
                }

                Rectangle {
                    anchors.right: parent.right
                    width: 6
                    height: parent.height
                    color: "#e8e0c8"
                    opacity: 0.9
                }

                Text {
                    visible: !(root.book && root.book.cover)
                    x: 18
                    y: 16
                    text: root.book ? root.book.category : ""
                    color: root.ink
                    opacity: 0.8
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 11
                }

                Text {
                    visible: !(root.book && root.book.cover)
                    x: 18
                    y: 64
                    width: parent.width - 42
                    text: root.book ? root.book.title : ""
                    color: root.ink
                    font.family: "Noto Serif"
                    font.pixelSize: 21
                    wrapMode: Text.Wrap
                    maximumLineCount: 5
                }

                Text {
                    visible: !(root.book && root.book.cover)
                    x: 18
                    y: parent.height - 38
                    width: parent.width - 42
                    text: root.book ? root.book.author : ""
                    color: root.ink
                    opacity: 0.85
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 12
                    elide: Text.ElideRight
                }
            }
        }

        Rectangle {
            anchors.fill: parent
            color: "#000000"
            opacity: Math.abs(Math.sin(root.flyAngle * Math.PI / 180)) * 0.32 * Math.max(root.spineFaceOpacity, root.frontFaceOpacity)
        }
    }

    SequentialAnimation {
        id: openAnim

        onFinished: root.busy = false

        ParallelAnimation {
            NumberAnimation {
                target: fly
                property: "x"
                to: root.vertical ? root.srcX + 16 : root.srcX
                duration: 160
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: fly
                property: "y"
                to: root.vertical ? root.srcY : root.srcY - 16
                duration: 160
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "flyAngle"
                to: -34
                duration: 160
                easing.type: Easing.OutCubic
            }
        }

        ParallelAnimation {
            NumberAnimation {
                target: fly
                property: "x"
                to: root.frontX()
                duration: 680
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: fly
                property: "y"
                to: root.frontY()
                duration: 680
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: fly
                property: "width"
                to: root.frontW
                duration: 680
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: fly
                property: "height"
                to: root.frontH
                duration: 680
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "flyAngle"
                to: 22
                duration: 680
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "flyZ"
                to: 0
                duration: 680
                easing.type: Easing.InOutCubic
            }

            SequentialAnimation {
                PauseAnimation {
                    duration: 360
                }
                NumberAnimation {
                    target: root
                    property: "spineFaceOpacity"
                    to: 0
                    duration: 200
                }
            }

            SequentialAnimation {
                PauseAnimation {
                    duration: 340
                }
                NumberAnimation {
                    target: root
                    property: "frontFaceOpacity"
                    to: 1
                    duration: 240
                }
            }
        }

        PauseAnimation {
            duration: 50
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "frontFaceOpacity"
                to: 0
                duration: 160
            }
            NumberAnimation {
                target: root
                property: "spreadOpacity"
                to: 1
                duration: 180
            }
            NumberAnimation {
                target: root
                property: "spreadScale"
                to: 1
                duration: 600
                easing.type: Easing.OutCubic
            }

            SequentialAnimation {
                PauseAnimation {
                    duration: 120
                }
                NumberAnimation {
                    target: root
                    property: "coverAngle"
                    to: -158
                    duration: 620
                    easing.type: Easing.InOutCubic
                }
            }

            SequentialAnimation {
                PauseAnimation {
                    duration: 460
                }
                NumberAnimation {
                    target: root
                    property: "detailsOpacity"
                    to: 1
                    duration: 260
                }
            }
        }
    }

    SequentialAnimation {
        id: exitAnim

        onFinished: {
            root.busy = false;
            root.isOpen = false;
            root.visible = false;
            root.closed();
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "detailsOpacity"
                to: 0
                duration: 180
            }
            SequentialAnimation {
                PauseAnimation {
                    duration: 80
                }
                NumberAnimation {
                    target: root
                    property: "coverAngle"
                    to: 0
                    duration: 480
                    easing.type: Easing.InOutCubic
                }
            }
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "spreadOpacity"
                to: 0
                duration: 180
            }
            SequentialAnimation {
                PauseAnimation {
                    duration: 40
                }
                NumberAnimation {
                    target: root
                    property: "frontFaceOpacity"
                    to: 1
                    duration: 200
                }
            }
        }

        ParallelAnimation {
            NumberAnimation {
                target: fly
                property: "x"
                to: root.srcX
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: fly
                property: "y"
                to: root.srcY
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: fly
                property: "width"
                to: root.srcW
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: fly
                property: "height"
                to: root.srcH
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "flyAngle"
                to: 18
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "flyZ"
                to: root.srcZ
                duration: 620
                easing.type: Easing.InOutCubic
            }

            SequentialAnimation {
                PauseAnimation {
                    duration: 380
                }
                NumberAnimation {
                    target: root
                    property: "spineFaceOpacity"
                    to: 1
                    duration: 220
                }
            }

            SequentialAnimation {
                PauseAnimation {
                    duration: 420
                }
                NumberAnimation {
                    target: root
                    property: "frontFaceOpacity"
                    to: 0
                    duration: 180
                }
            }
        }
    }
}
