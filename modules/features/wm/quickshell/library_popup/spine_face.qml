import QtQuick
import "look.js" as Look

// The visible face of one book spine: cloth colour with edge shading and
// one of four printed styles (bands, paper label, sans, foil). Title runs
// down the spine in a rotated host; inside the label style the host is
// clipped to the cream label plate instead.
Item {
    id: root

    required property var book
    required property var look
    required property var themeObj
    // Vertical shelf: the whole spine is rotated +90, so the text host
    // counter-rotates -90 and titles still read left to right.
    property bool flipText: false
    // Hovered/selected: slightly smaller title type over the grown spine.
    property bool revealed: false
    readonly property string ink: look.style === "foil" ? "#ecd391" : look.fg
    readonly property string titleFamily: look.style === "sans" ? "FiraCode Nerd Font" : "Noto Serif"
    // Short titles (1-2 words) get a small patch plate sized to their
    // text instead of the default long label plate.
    readonly property bool patchy: (book.title || "").trim().split(/\s+/).filter(w => w.length > 0).length <= 2
    readonly property real patchH: Math.max(52, Math.min(96, (book.title || "").length * 6.5 + 26))

    component SpineText: Item {
        required property string ink
        required property string fam
        property var book
        property var look

        Column {
            anchors.centerIn: parent
            width: parent.width
            spacing: 5

            Text {
                width: parent.width
                text: root.book.title
                color: parent.parent.ink
                font.family: parent.parent.fam
                font.pixelSize: root.revealed ? (root.look.w >= 40 ? 11 : 9) : (root.look.w >= 40 ? 13 : 11)
                elide: Text.ElideRight
                maximumLineCount: 1
            }

            Text {
                visible: root.look.w >= 40 && Look.surname(root.book.author) !== ""
                text: Look.surname(root.book.author)
                color: parent.parent.ink
                opacity: 0.82
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 9
                elide: Text.ElideRight
                maximumLineCount: 1
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        color: root.look.color
        radius: 2
        border.width: 1
        border.color: Qt.rgba(0, 0, 0, 0.28)
        clip: true

        // Cloth light (gloss .spine::before): cylindrical shading with a
        // highlight band near the left edge, plus a faint 3px weave.
        Rectangle {
            anchors.fill: parent
            radius: 2
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop {
                    position: 0.0
                    color: Qt.rgba(0, 0, 0, 0.24)
                }
                GradientStop {
                    position: 0.15
                    color: Qt.rgba(1, 1, 1, 0.13)
                }
                GradientStop {
                    position: 0.32
                    color: Qt.rgba(1, 1, 1, 0.04)
                }
                GradientStop {
                    position: 0.58
                    color: Qt.rgba(0, 0, 0, 0.0)
                }
                GradientStop {
                    position: 1.0
                    color: Qt.rgba(0, 0, 0, 0.2)
                }
            }
        }

        Canvas {
            anchors.fill: parent

            Component.onCompleted: requestPaint()

            onPaint: {
                const ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);
                ctx.strokeStyle = "rgba(255,255,255,0.035)";
                ctx.lineWidth = 1;
                for (let y = 1; y < height; y += 3) {
                    ctx.beginPath();
                    ctx.moveTo(0, y);
                    ctx.lineTo(width, y);
                    ctx.stroke();
                }
            }
        }

        Repeater {
            model: root.look.style === "bands" ? 4 : 0

            Rectangle {
                required property int index
                x: 4
                width: root.width - 8
                height: 1
                y: index < 2 ? 4 + index * 6 : root.height - 16 + (index - 2) * 6
                color: root.ink
                opacity: index % 2 === 0 ? 0.55 : 0.35
            }
        }

        Text {
            visible: root.look.style === "sans"
            anchors.horizontalCenter: parent.horizontalCenter
            y: 4
            text: root.look.glyph || ""
            color: root.ink
            opacity: 0.9
            font.family: "FiraCode Nerd Font"
            font.pixelSize: root.look.w >= 36 ? 15 : 12
        }

        Text {
            visible: root.look.style === "foil"
            anchors.horizontalCenter: parent.horizontalCenter
            y: 6
            text: "◆"
            color: "#ecd391"
            font.pixelSize: 8
        }

        Text {
            visible: root.book.favorite === true
            x: parent.width - 15
            y: 4
            text: "★"
            color: root.ink
            opacity: 0.9
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 10
        }

        Rectangle {
            id: labelPlate
            visible: root.look.style === "label"
            x: 4
            y: root.patchy ? (root.height - root.patchH) / 2 : root.height * 0.16
            width: root.width - 8
            height: root.patchy ? root.patchH : Math.min(root.height * 0.54, 96)
            color: "#ece1c8"
            radius: 1
            border.width: 1
            border.color: "#8a7a5c"

            Rectangle {
                anchors.fill: parent
                anchors.margins: 3
                color: "transparent"
                border.width: 1
                border.color: "#8a7a5c"
            }

            SpineText {
                width: labelPlate.height - 8
                height: labelPlate.width - 6
                anchors.centerIn: labelPlate
                rotation: root.flipText ? -90 : 90
                ink: "#2a2520"
                fam: "Noto Serif"
                book: root.book
                look: root.look
            }
        }

        SpineText {
            visible: root.look.style !== "label"
            width: root.height - 52
            height: root.width
            anchors.centerIn: parent
            rotation: root.flipText ? -90 : 90
            ink: root.ink
            fam: root.titleFamily
            book: root.book
            look: root.look
        }

        // Hover glimmer: a soft diagonal light band sweeps the spine.
        Rectangle {
            id: sheen
            x: -width
            y: -root.height * 0.18
            width: root.width * 0.55
            height: root.height * 1.36
            rotation: -18
            transformOrigin: Item.Center
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop {
                    position: 0.0
                    color: Qt.rgba(1, 1, 1, 0.0)
                }
                GradientStop {
                    position: 0.5
                    color: Qt.rgba(1, 1, 1, 0.16)
                }
                GradientStop {
                    position: 1.0
                    color: Qt.rgba(1, 1, 1, 0.0)
                }
            }
        }

        NumberAnimation {
            id: sheenAnim
            target: sheen
            property: "x"
            from: -sheen.width
            to: root.width
            duration: 550
            easing.type: Easing.OutCubic
            running: false
        }

        Connections {
            target: root
            function onRevealedChanged() {
                if (root.revealed)
                    sheenAnim.restart();
            }
        }
    }
}
