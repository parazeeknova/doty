pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Services.Mpris

Item {
    id: root

    property url wallpaper
    property date time: new Date()
    property real progress: 0
    property bool busy: false
    property string feedback: ""
    signal submitted(string value)
    signal clearFeedback

    readonly property bool shaders: GraphicsInfo.api !== GraphicsInfo.Software
    readonly property int clockSize: Math.max(48, Math.round(Math.min(width * 0.21, height * 0.34, 420)))
    readonly property MprisPlayer player: {
        const players = Mpris.players.values;
        return players.find(player => player.playbackState === MprisPlaybackState.Playing) ?? players.find(player => player.playbackState === MprisPlaybackState.Paused) ?? null;
    }

    Theme {
        id: theme
    }

    Item {
        id: backdrop
        anchors.fill: parent

        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                GradientStop {
                    position: 0
                    color: Qt.darker(theme.bg_dark, 1.30)
                }
                GradientStop {
                    position: 0.52
                    color: Qt.tint(theme.bg, Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.19))
                }
                GradientStop {
                    position: 1
                    color: Qt.darker(theme.bg_dark, 1.50)
                }
            }
        }

        Image {
            anchors.fill: parent
            source: root.wallpaper
            fillMode: Image.PreserveAspectCrop
            sourceSize.width: Math.min(3840, Math.ceil(root.width * Screen.devicePixelRatio))
            sourceSize.height: Math.min(2160, Math.ceil(root.height * Screen.devicePixelRatio))
            asynchronous: true
            visible: status === Image.Ready
        }

        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                GradientStop {
                    position: 0
                    color: "#88080a0f"
                }
                GradientStop {
                    position: 0.46
                    color: "#47080a0f"
                }
                GradientStop {
                    position: 1
                    color: "#86080a0f"
                }
            }
        }
    }

    ShaderEffectSource {
        id: scene
        sourceItem: backdrop
        visible: false
    }

    component GlassSurface: ShaderEffect {
        id: glass
        required property Item shape
        required property vector4d sampleRect
        readonly property vector2d maskPixel: Qt.vector2d(1 / Math.max(1, width), 1 / Math.max(1, height))
        readonly property vector2d scenePixel: Qt.vector2d(1 / Math.max(1, root.width), 1 / Math.max(1, root.height))
        readonly property color tint: theme.accent
        readonly property var backdrop: scene
        property ShaderEffectSource silhouette: ShaderEffectSource {
            sourceItem: glass.shape
            hideSource: root.shaders
            visible: false
        }

        anchors.fill: shape
        visible: root.shaders
        fragmentShader: Qt.resolvedUrl("glass.frag.qsb")
    }

    Item {
        id: clock
        width: digits.width + 12
        height: digits.height + 12
        x: (root.width - width) / 2
        y: (root.height - height) / 2 - root.height * 0.44 * root.progress
        scale: 1 - root.progress * 0.88
        opacity: 1 - Math.max(0, (root.progress - 0.72) / 0.28)

        Item {
            id: clockText
            anchors.fill: parent

            Text {
                id: digits
                x: 6
                y: 6
                text: (root.time.getHours() % 12 || 12) + ":" + Qt.formatTime(root.time, "mm")
                textFormat: Text.PlainText
                color: root.shaders ? "white" : theme.fg
                font.family: "Noto Sans"
                font.weight: Font.Black
                font.pixelSize: root.clockSize
                font.letterSpacing: -root.clockSize * 0.05
            }
        }

        GlassSurface {
            shape: clockText
            sampleRect: Qt.vector4d((clock.x + clock.width * (1 - clock.scale) / 2) / Math.max(1, root.width), (clock.y + clock.height * (1 - clock.scale) / 2) / Math.max(1, root.height), clock.width * clock.scale / Math.max(1, root.width), clock.height * clock.scale / Math.max(1, root.height))
        }
    }

    Item {
        id: control
        readonly property bool enteringPassword: password.length > 0 || root.busy || root.feedback !== ""

        width: Math.max(44, Math.min(root.width - 32, 218))
        height: 42
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.max(22, (root.height - clock.height) / 2 - height - Math.min(root.height * 0.065, 80))
        opacity: 1 - Math.min(1, root.progress * 2.6)

        Item {
            id: badge
            width: root.player ? control.width : height
            height: control.height
            anchors.horizontalCenter: parent.horizontalCenter
            visible: !control.enteringPassword
            z: 1

            Rectangle {
                id: badgeShape
                anchors.fill: parent
                radius: height / 2
                color: root.shaders ? "white" : theme.bg_light
            }

            GlassSurface {
                shape: badgeShape
                sampleRect: Qt.vector4d((control.x + badge.x) / Math.max(1, root.width), control.y / Math.max(1, root.height), badge.width / Math.max(1, root.width), badge.height / Math.max(1, root.height))
            }

            Rectangle {
                anchors.fill: parent
                radius: height / 2
                color: "#66050911"
                border.color: "#50ffffff"
            }

            Canvas {
                anchors.centerIn: parent
                width: 16
                height: 16
                visible: !root.player

                onPaint: {
                    const ctx = getContext("2d");
                    ctx.clearRect(0, 0, width, height);
                    ctx.lineWidth = 1.4;
                    ctx.strokeStyle = "#f6f7ff";
                    ctx.beginPath();
                    ctx.moveTo(4.8, 7);
                    ctx.lineTo(4.8, 4.9);
                    ctx.bezierCurveTo(4.8, 0.7, 11.2, 0.7, 11.2, 4.9);
                    ctx.lineTo(11.2, 7);
                    ctx.stroke();
                    ctx.beginPath();
                    ctx.roundedRect(2.7, 7, 10.6, 7.4, 1.8, 1.8);
                    ctx.stroke();
                }
            }

            LockMedia {
                anchors.fill: parent
                anchors.margins: 5
                player: root.player
                visible: root.player !== null
            }
        }

        TextInput {
            id: password
            anchors.fill: parent
            verticalAlignment: TextInput.AlignVCenter
            horizontalAlignment: TextInput.AlignLeft
            clip: true
            opacity: control.enteringPassword ? 1 : 0
            focus: true
            readOnly: root.busy
            color: "#f6f7ff"
            font.family: "Noto Sans"
            font.pixelSize: 18
            font.letterSpacing: 4
            echoMode: TextInput.Password
            inputMethodHints: Qt.ImhHiddenText | Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
            passwordMaskDelay: 0
            selectByMouse: false
            cursorVisible: control.enteringPassword && activeFocus && !root.busy
            Accessible.name: "Password"

            onActiveFocusChanged: if (!activeFocus)
                clear()
            onTextEdited: if (root.feedback !== "")
                root.clearFeedback()
            onAccepted: {
                if (length === 0 || root.busy)
                    return;
                const value = text;
                clear();
                root.submitted(value);
            }

            Keys.onEscapePressed: {
                clear();
                root.clearFeedback();
            }
        }

        Text {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            visible: root.busy || (root.feedback !== "" && password.length === 0)
            text: root.busy ? "Unlocking…" : root.feedback
            textFormat: Text.PlainText
            color: root.busy ? password.color : theme.error
            style: Text.Outline
            styleColor: "#be11131b"
            font.family: "Noto Sans"
            font.pixelSize: 13
        }
    }
}
