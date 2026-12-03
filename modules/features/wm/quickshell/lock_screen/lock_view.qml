pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: root

    property url wallpaper
    property date time: new Date()
    property real progress: 0
    property bool busy: false
    property string feedback: ""
    signal submitted(string value)

    readonly property bool shaders: GraphicsInfo.api !== GraphicsInfo.Software
    readonly property int clockSize: Math.max(48, Math.round(Math.min(width * 0.21, height * 0.34, 420)))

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
        id: capsule
        property bool opened: false
        readonly property bool expanded: opened || password.length > 0 || root.busy || root.feedback !== ""

        width: expanded ? Math.min(root.width - 48, 320) : height
        height: 58
        x: (root.width - width) / 2
        y: Math.max(22, (root.height - clock.height) / 2 - height - Math.min(root.height * 0.065, 80))
        opacity: 1 - Math.min(1, root.progress * 2.6)

        Behavior on width {
            NumberAnimation {
                duration: 195
                easing.type: Easing.OutCubic
            }
        }

        Rectangle {
            id: pillShape
            anchors.fill: parent
            radius: height / 2
            color: root.shaders ? "white" : theme.bg_light
        }

        GlassSurface {
            shape: pillShape
            sampleRect: Qt.vector4d(capsule.x / Math.max(1, root.width), capsule.y / Math.max(1, root.height), capsule.width / Math.max(1, root.width), capsule.height / Math.max(1, root.height))
        }

        Rectangle {
            anchors.fill: parent
            radius: height / 2
            color: "#56050911"
            border.color: root.feedback !== "" ? theme.error : "#50ffffff"
        }

        Text {
            text: "\uf023"
            x: 19
            anchors.verticalCenter: parent.verticalCenter
            width: 20
            horizontalAlignment: Text.AlignHCenter
            color: "#f6f7ff"
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 19
        }

        MouseArea {
            anchors.fill: parent
            enabled: !capsule.expanded && !root.busy
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                capsule.opened = true;
                password.forceActiveFocus();
            }
        }

        TextInput {
            id: password
            x: 49
            anchors.right: parent.right
            anchors.rightMargin: 20
            anchors.verticalCenter: parent.verticalCenter
            height: parent.height
            verticalAlignment: TextInput.AlignVCenter
            clip: true
            opacity: capsule.expanded ? 1 : 0
            focus: true
            readOnly: root.busy
            color: "#f6f7ff"
            font.family: "Noto Sans"
            font.pixelSize: 16
            echoMode: TextInput.Password
            inputMethodHints: Qt.ImhHiddenText | Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
            passwordMaskDelay: 0
            selectByMouse: false
            cursorVisible: capsule.expanded && activeFocus && !root.busy
            Accessible.name: "Password"

            onActiveFocusChanged: if (!activeFocus)
                clear()
            onAccepted: {
                if (length === 0 || root.busy)
                    return;
                capsule.opened = true;
                const value = text;
                clear();
                root.submitted(value);
            }

            Keys.onEscapePressed: {
                clear();
                capsule.opened = false;
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: capsule.expanded && password.length === 0 && capsule.width >= 160
                text: root.busy ? "Unlocking…" : "Password"
                color: "#b9e3e7f0"
                font: password.font
            }
        }

        Text {
            anchors.top: parent.bottom
            anchors.topMargin: 8
            anchors.horizontalCenter: parent.horizontalCenter
            visible: root.feedback !== "" && !root.busy
            text: root.feedback
            color: theme.error
            style: Text.Outline
            styleColor: "#be11131b"
            font.family: "Noto Sans"
            font.pixelSize: 13
        }
    }
}
