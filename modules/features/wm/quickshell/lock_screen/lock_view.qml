pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Services.Mpris

FocusScope {
    id: root

    property url wallpaper
    property date time: new Date()
    property real entrance: 1
    property real exitProgress: 0
    property bool busy: false
    property string feedback: ""
    signal submitted(string value)
    signal clearFeedback

    readonly property bool shaders: GraphicsInfo.api !== GraphicsInfo.Software
    readonly property real contentOpacity: entrance * (1 - exitProgress)
    readonly property bool windowActive: Window.window?.active ?? false
    readonly property int clockSize: Math.max(48, Math.round(Math.min(width * 0.21, height * 0.34, 420)))
    readonly property MprisPlayer player: {
        const players = Mpris.players.values;
        return players.find(player => player.playbackState === MprisPlaybackState.Playing) ?? players.find(player => player.playbackState === MprisPlaybackState.Paused) ?? null;
    }

    focus: true

    function refocus(): void {
        // Set this window's focus item even if the Wayland seat has not re-entered yet.
        password.forceActiveFocus(Qt.ActiveWindowFocusReason);
    }

    onWindowActiveChanged: if (windowActive)
        refocus()

    Theme {
        id: theme
    }

    Item {
        id: backdrop
        anchors.fill: parent
        opacity: root.entrance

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
            opacity: status === Image.Ready ? 1 : 0

            Behavior on opacity {
                NumberAnimation {
                    duration: 230
                    easing.type: Easing.OutCubic
                }
            }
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
        anchors.centerIn: parent
        opacity: root.contentOpacity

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
            sampleRect: Qt.vector4d(clock.x / Math.max(1, root.width), clock.y / Math.max(1, root.height), clock.width / Math.max(1, root.width), clock.height / Math.max(1, root.height))
        }
    }

    Item {
        id: control
        readonly property bool enteringPassword: password.length > 0 || root.busy || root.feedback !== ""
        readonly property bool showingMedia: root.player !== null && !enteringPassword
        readonly property int passwordWidth: Math.min(width, 292)

        width: Math.max(42, Math.min(root.width - 32, 424))
        height: 104
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.max(16, clock.y - height - Math.min(root.height * 0.05, 72))
        opacity: root.contentOpacity

        Item {
            id: badge
            width: control.enteringPassword ? control.passwordWidth : (control.showingMedia ? control.width : 42)
            height: control.enteringPassword ? 54 : (control.showingMedia ? control.height : 42)
            anchors.centerIn: parent
            clip: true

            Behavior on width {
                NumberAnimation {
                    duration: 250
                    easing.type: Easing.OutCubic
                }
            }

            Behavior on height {
                NumberAnimation {
                    duration: 250
                    easing.type: Easing.OutCubic
                }
            }

            Rectangle {
                id: badgeShape
                anchors.fill: parent
                radius: Math.min(height / 2, 23)
                color: root.shaders ? "white" : theme.bg_light
            }

            GlassSurface {
                shape: badgeShape
                sampleRect: Qt.vector4d((control.x + badge.x) / Math.max(1, root.width), (control.y + badge.y) / Math.max(1, root.height), badge.width / Math.max(1, root.width), badge.height / Math.max(1, root.height))
            }

            Rectangle {
                anchors.fill: parent
                radius: badgeShape.radius
                color: "#77050911"
                border.color: root.feedback === "" ? "#50ffffff" : theme.error
            }

            Canvas {
                anchors.centerIn: parent
                width: 16
                height: 16
                visible: !root.player && !control.enteringPassword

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
                anchors.centerIn: parent
                width: control.width - 24
                height: control.height - 24
                player: root.player
                enabled: control.showingMedia
                visible: opacity > 0
                opacity: enabled ? 1 : 0
                z: 1
                onInteracted: password.forceActiveFocus(Qt.MouseFocusReason)

                Behavior on opacity {
                    NumberAnimation {
                        duration: 130
                    }
                }
            }

            TextInput {
                id: password
                anchors.centerIn: parent
                width: Math.max(10, control.passwordWidth - 36)
                height: 54
                verticalAlignment: TextInput.AlignVCenter
                horizontalAlignment: TextInput.AlignLeft
                clip: true
                opacity: control.enteringPassword ? 1 : 0
                focus: true
                readOnly: root.busy
                color: "#f6f7ff"
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 18
                font.letterSpacing: 4
                echoMode: TextInput.Password
                inputMethodHints: Qt.ImhHiddenText | Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                passwordMaskDelay: 0
                selectByMouse: false
                cursorVisible: control.enteringPassword && activeFocus && !root.busy && length > 0
                Accessible.name: "Password"

                Behavior on opacity {
                    NumberAnimation {
                        duration: 135
                    }
                }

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
                anchors.left: password.left
                anchors.right: password.right
                anchors.verticalCenter: parent.verticalCenter
                visible: root.busy || (root.feedback !== "" && password.length === 0)
                text: root.busy ? "Unlocking…" : root.feedback
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: root.busy ? password.color : theme.error
                font.family: password.font.family
                font.pixelSize: 12
            }
        }
    }
}
