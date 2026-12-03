pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Services.Mpris

Item {
    id: media

    required property MprisPlayer player
    readonly property bool canPrevious: player !== null && player.canControl && player.canGoPrevious
    readonly property bool canToggle: player !== null && player.canControl && player.canTogglePlaying
    readonly property bool showActions: hover.hovered && (canPrevious || canToggle)

    Rectangle {
        id: artwork
        x: 2
        anchors.verticalCenter: parent.verticalCenter
        width: 28
        height: width
        radius: 4
        color: "#40ffffff"

        Text {
            anchors.centerIn: parent
            visible: cover.status !== Image.Ready
            text: "\uf001"
            color: "#f6f7ff"
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 12
        }

        Image {
            id: cover
            anchors.fill: parent
            source: media.player?.trackArtUrl ?? ""
            sourceSize.width: 64
            sourceSize.height: 64
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
        }
    }

    Item {
        anchors.left: artwork.right
        anchors.leftMargin: 9
        anchors.right: parent.right
        anchors.rightMargin: 7
        anchors.top: parent.top
        anchors.bottom: parent.bottom

        HoverHandler {
            id: hover
        }

        Text {
            anchors.fill: parent
            visible: !media.showActions
            text: media.player?.trackTitle || media.player?.identity || ""
            textFormat: Text.PlainText
            elide: Text.ElideRight
            verticalAlignment: Text.AlignVCenter
            color: "#f6f7ff"
            font.family: "Noto Sans"
            font.pixelSize: 12
            font.weight: Font.Medium
        }

        Row {
            anchors.centerIn: parent
            spacing: 11
            visible: media.showActions

            MediaButton {
                enabled: media.canPrevious
                glyph: "\uf048"
                Accessible.name: "Previous track"
                onClicked: media.player?.previous()
            }

            MediaButton {
                enabled: media.canToggle
                glyph: media.player?.isPlaying ? "\uf04c" : "\uf04b"
                Accessible.name: media.player?.isPlaying ? "Pause" : "Play"
                onClicked: media.player?.togglePlaying()
            }
        }
    }

    component MediaButton: MouseArea {
        id: button
        required property string glyph

        width: 28
        height: 28
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        opacity: enabled ? 1 : 0.35
        Accessible.role: Accessible.Button

        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: button.containsMouse ? "#39ffffff" : "transparent"
        }

        Text {
            anchors.centerIn: parent
            text: button.glyph
            color: "#f6f7ff"
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 12
        }
    }
}
