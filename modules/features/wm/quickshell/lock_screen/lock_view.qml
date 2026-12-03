pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Shapes
import Quickshell.Services.Mpris

FocusScope {
    id: root

    property url backgroundImage
    property url softBackgroundImage
    property url blurredBackgroundImage
    property date time: new Date()
    property real entrance: 1
    property real exitProgress: 0
    property bool busy: false
    property bool authenticated: false
    property bool rejected: false
    property string feedback: ""
    signal submitted(string value)
    signal clearFeedback

    readonly property bool shaders: GraphicsInfo.api !== GraphicsInfo.Software
    readonly property real blurAmount: entrance * (1 - exitProgress)
    readonly property real contentOpacity: entrance * (1 - exitProgress) * (1 - exitProgress)
    readonly property bool windowActive: Window.window?.active ?? false
    readonly property int clockSize: Math.max(48, Math.round(Math.min(width * 0.21, height * 0.34, 420)))
    readonly property int dateGap: Math.max(14, Math.min(24, Math.round(clockSize * 0.08)))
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
    onRejectedChanged: if (rejected)
        shake.restart()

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

        DesktopFrame {
            anchors.fill: parent
        }

        DesktopFrame {
            anchors.fill: parent
            source: root.softBackgroundImage
            // Blend all three blur levels without an abrupt switch at the midpoint.
            opacity: 2 * root.blurAmount / (1 + root.blurAmount)
        }

        DesktopFrame {
            anchors.fill: parent
            source: root.blurredBackgroundImage
            opacity: root.blurAmount * root.blurAmount
        }

        Rectangle {
            anchors.fill: parent
            opacity: root.blurAmount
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

    component DesktopFrame: Image {
        source: root.backgroundImage
        fillMode: Image.PreserveAspectCrop
    }

    ShaderEffectSource {
        id: scene
        sourceItem: backdrop
        textureSize: Qt.size(Math.max(1, Math.ceil(root.width / 2)), Math.max(1, Math.ceil(root.height / 2)))
        visible: false
    }

    component GlassSurface: ShaderEffect {
        id: glass
        required property Item shape
        required property vector4d sampleRect
        property bool textMask: false
        readonly property vector2d maskPixel: Qt.vector2d(1 / Math.max(1, width), 1 / Math.max(1, height))
        readonly property vector2d scenePixel: Qt.vector2d(1 / Math.max(1, root.width), 1 / Math.max(1, root.height))
        readonly property color tint: theme.accent
        readonly property var backdrop: scene
        property ShaderEffectSource silhouette: ShaderEffectSource {
            sourceItem: glass.shape
            hideSource: root.shaders
            textureSize: glass.textMask ? Qt.size(Math.max(1, Math.ceil(glass.width * 2)), Math.max(1, Math.ceil(glass.height * 2))) : Qt.size(0, 0)
            smooth: true
            mipmap: glass.textMask
            visible: false
        }

        anchors.fill: shape
        visible: root.shaders
        fragmentShader: Qt.resolvedUrl("glass.frag.qsb")
    }

    component GlassText: Item {
        id: line

        property alias text: label.text
        property alias font: label.font
        readonly property real inkTop: label.y + label.baselineOffset + metrics.ink.y
        readonly property real inkBottom: inkTop + metrics.ink.height
        width: label.implicitWidth + 12
        height: label.implicitHeight + 12

        FontMetrics {
            id: metrics
            readonly property rect ink: font.pixelSize > 0 ? tightBoundingRect(label.text) : Qt.rect(0, 0, 0, 0)
            font: label.font
        }

        Item {
            id: outline
            anchors.fill: parent

            Text {
                id: label
                x: 6
                y: 6
                textFormat: Text.PlainText
                renderType: root.shaders ? Text.CurveRendering : Text.QtRendering
                color: root.shaders ? "white" : theme.fg
                font.family: "Noto Sans"
            }
        }

        GlassSurface {
            shape: outline
            textMask: true
            sampleRect: Qt.vector4d(line.x / Math.max(1, root.width), line.y / Math.max(1, root.height), line.width / Math.max(1, root.width), line.height / Math.max(1, root.height))
        }
    }

    GlassText {
        id: clock
        anchors.horizontalCenter: parent.horizontalCenter
        y: (root.height - inkTop - inkBottom - detailsHeight) / 2
        readonly property real detailsHeight: root.dateGap + dateLine.inkBottom - dateLine.inkTop
        opacity: root.contentOpacity
        text: (root.time.getHours() % 12 || 12) + ":" + Qt.formatTime(root.time, "mm")
        font.weight: Font.Light
        font.pixelSize: root.clockSize
        font.letterSpacing: -root.clockSize * 0.035
    }

    GlassText {
        id: dateLine
        anchors.horizontalCenter: parent.horizontalCenter
        y: clock.y + clock.inkBottom + root.dateGap - inkTop
        opacity: root.contentOpacity
        text: Qt.formatDate(root.time, "dddd, d MMMM")
        font.weight: Font.Medium
        font.pixelSize: Math.max(15, Math.min(32, Math.round(root.clockSize * 0.10)))
    }

    Item {
        id: control
        readonly property bool enteringPassword: !root.authenticated && (password.length > 0 || root.busy || root.rejected || root.feedback !== "")
        readonly property bool showingMedia: !root.authenticated && !enteringPassword && root.player !== null
        readonly property int passwordWidth: Math.min(width, 292)

        width: Math.max(42, Math.min(root.width - 32, 424))
        height: 104
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.max(16, clock.y + clock.inkTop - height - Math.min(root.height * 0.12, 108))
        opacity: root.authenticated ? root.entrance * Math.min(1, 2 * (1 - root.exitProgress)) : root.contentOpacity

        Item {
            id: badge
            property real shakeOffset: 0
            width: control.enteringPassword ? control.passwordWidth : (control.showingMedia ? control.width : 42)
            height: control.enteringPassword ? 54 : (control.showingMedia ? control.height : 42)
            anchors.centerIn: parent
            anchors.horizontalCenterOffset: shakeOffset
            clip: true

            SequentialAnimation {
                id: shake

                NumberAnimation {
                    target: badge
                    property: "shakeOffset"
                    to: -8
                    duration: 42
                }
                NumberAnimation {
                    target: badge
                    property: "shakeOffset"
                    to: 8
                    duration: 62
                }
                NumberAnimation {
                    target: badge
                    property: "shakeOffset"
                    to: -5
                    duration: 54
                }
                NumberAnimation {
                    target: badge
                    property: "shakeOffset"
                    to: 3
                    duration: 47
                }
                NumberAnimation {
                    target: badge
                    property: "shakeOffset"
                    to: 0
                    duration: 55
                    easing.type: Easing.OutQuad
                }
            }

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
                border.color: shake.running || root.feedback !== "" ? theme.error : "#50ffffff"

                Behavior on border.color {
                    ColorAnimation {
                        duration: 130
                    }
                }
            }

            Shape {
                anchors.centerIn: parent
                width: 22
                height: 22
                preferredRendererType: Shape.CurveRenderer
                visible: opacity > 0
                opacity: (root.authenticated ? badge.width <= 88 : (!root.player && !control.enteringPassword)) ? 1 : 0

                Behavior on opacity {
                    NumberAnimation {
                        duration: 95
                    }
                }

                ShapePath {
                    fillColor: "transparent"
                    strokeColor: "#f6f7ff"
                    strokeWidth: 1.6
                    capStyle: ShapePath.RoundCap
                    joinStyle: ShapePath.RoundJoin

                    PathSvg {
                        path: root.authenticated ? "M6.5 10 V6.5 A4.5 4.5 0 0 1 15.5 6.5" : "M6.5 10 V6.5 A4.5 4.5 0 0 1 15.5 6.5 V10"
                    }

                    PathSvg {
                        path: "M6 10 H16 Q18 10 18 12 V17 Q18 19 16 19 H6 Q4 19 4 17 V12 Q4 10 6 10 Z"
                    }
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
                readOnly: root.busy || root.authenticated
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
                Accessible.description: root.rejected ? "Incorrect password" : ""

                Behavior on opacity {
                    NumberAnimation {
                        duration: 135
                    }
                }

                onActiveFocusChanged: if (!activeFocus)
                    clear()
                onTextEdited: if (root.rejected || root.feedback !== "")
                    root.clearFeedback()
                onAccepted: {
                    if (length === 0 || readOnly)
                        return;
                    const value = text;
                    root.submitted(value);
                    clear();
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
                visible: root.feedback !== "" && password.length === 0
                text: root.feedback
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: theme.error
                font.family: password.font.family
                font.pixelSize: 12
            }
        }
    }
}
