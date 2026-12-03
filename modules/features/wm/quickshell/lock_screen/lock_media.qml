pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris

Item {
    id: media

    required property MprisPlayer player
    readonly property bool canControl: player !== null && player.canControl
    readonly property string fontFamily: "FiraCode Nerd Font"
    readonly property string playerName: player?.identity || player?.desktopEntry || ""
    readonly property string trackUrl: String(player?.metadata["xesam:url"] ?? "")
    readonly property string sourceName: {
        const domain = trackUrl.match(/^https?:\/\/([^/:?#]+)/i)?.[1].toLowerCase() ?? "";
        if (domain === "music.youtube.com")
            return "YouTube Music";
        if (domain === "youtu.be" || domain === "youtube.com" || domain.endsWith(".youtube.com"))
            return "YouTube";
        if (domain === "open.spotify.com")
            return "Spotify";
        return "";
    }
    readonly property string playbackDescription: {
        const status = player?.isPlaying ? "Playing" : "Paused";
        if (sourceName !== "" && playerName !== "" && sourceName.toLowerCase() !== playerName.toLowerCase())
            return status + " on " + sourceName + " in " + playerName;
        return playerName === "" ? status : status + " in " + playerName;
    }
    property string outputStatus: ""
    signal interacted

    Process {
        id: cycleOutput
        command: [(Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/quickshell/volume_popup/get_audio_status", "--cycle-output"]

        stdout: StdioCollector {
            id: outputName
        }

        onExited: (code, status) => {
            media.outputStatus = code === 0 && status === 0 ? outputName.text.trim() : "Could not switch audio output";
            clearOutput.restart();
        }
    }

    Timer {
        id: clearOutput
        interval: 2400
        onTriggered: media.outputStatus = ""
    }

    Rectangle {
        id: artwork
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(parent.height, parent.width * 0.32)
        height: width
        radius: 12
        color: "#2dffffff"

        Text {
            anchors.centerIn: parent
            visible: cover.status !== Image.Ready
            text: "\uf001"
            color: "#f6f7ff"
            font.family: media.fontFamily
            font.pixelSize: 22
        }

        Image {
            id: cover
            anchors.fill: parent
            source: media.player?.trackArtUrl ?? ""
            sourceSize.width: 192
            sourceSize.height: 192
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            clip: true
            layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
            layer.effect: MultiEffect {
                maskEnabled: true
                maskSource: coverMask
            }
        }

        Rectangle {
            id: coverMask
            anchors.fill: parent
            radius: artwork.radius
            visible: false
            layer.enabled: cover.layer.enabled
        }
    }

    Item {
        id: details
        readonly property int buttonSize: width >= 170 ? 38 : 30

        anchors.left: artwork.right
        anchors.leftMargin: 16
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.topMargin: 2
            spacing: 2

            Text {
                width: parent.width
                text: media.player?.trackTitle || media.playerName
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: "#f6f7ff"
                font.family: media.fontFamily
                font.pixelSize: 17
                font.bold: true
            }

            Text {
                width: parent.width
                text: media.outputStatus || media.playbackDescription
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: "#b4bbc9"
                font.family: media.fontFamily
                font.pixelSize: 11
            }
        }

        Row {
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            spacing: 6

            MediaButton {
                enabled: media.canControl && media.player.canGoPrevious
                glyph: "\uf048"
                Accessible.name: "Previous track"
                onClicked: media.player?.previous()
            }

            MediaButton {
                enabled: media.canControl && media.player.canTogglePlaying
                glyph: media.player?.isPlaying ? "\uf04c" : "\uf04b"
                Accessible.name: media.player?.isPlaying ? "Pause" : "Play"
                onClicked: media.player?.togglePlaying()
            }

            MediaButton {
                enabled: media.canControl && media.player.canGoNext
                glyph: "\uf051"
                Accessible.name: "Next track"
                onClicked: media.player?.next()
            }
        }

        MediaButton {
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            enabled: !cycleOutput.running
            glyph: "\uf028"
            Accessible.name: "Switch audio output"
            onClicked: cycleOutput.running = true
        }
    }

    component MediaButton: MouseArea {
        id: button
        required property string glyph

        width: details.buttonSize
        height: width
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        opacity: enabled ? 1 : 0.35
        Accessible.role: Accessible.Button
        onPressed: media.interacted()

        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: button.containsMouse ? "#39ffffff" : "transparent"
        }

        Text {
            anchors.fill: parent
            text: button.glyph
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            color: "#f6f7ff"
            font.family: media.fontFamily
            font.pixelSize: 19
        }
    }
}
