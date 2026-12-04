pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets

Item {
    id: card

    required property var window
    required property int workspace
    required property var theme
    required property bool captureEnabled
    required property real planeWidth
    required property real vanishingY
    signal chosen

    readonly property var client: window?.lastIpcObject
    readonly property var dimensions: client?.size ?? [1600, 900]
    readonly property real windowScale: Math.min(planeWidth / Math.max(1, dimensions[0]), (height - 30) / Math.max(1, dimensions[1]))
    readonly property bool hovered: hit.containsMouse
    readonly property bool previewReady: preview.item?.hasContent ?? false
    readonly property string appId: client?.class || client?.initialClass || window?.wayland?.appId || ""
    readonly property var desktopEntry: {
        const entries = DesktopEntries.applications.values;
        return appId && entries.length ? DesktopEntries.heuristicLookup(appId) : null;
    }
    readonly property string appIcon: Quickshell.iconPath(desktopEntry?.icon || appId || "application-x-executable", "application-x-executable")

    Item {
        id: plane
        width: Math.max(24, card.dimensions[0] * card.windowScale)
        height: Math.max(24, card.dimensions[1] * card.windowScale)
        x: card.width - width - (card.hovered ? 27 : 19)
        y: (card.height - height) / 2
        Behavior on x {
            NumberAnimation {
                duration: 210
                easing.type: Easing.OutCubic
            }
        }

        transform: Rotation {
            origin.x: plane.width
            origin.y: card.vanishingY - plane.y
            axis {
                x: 0
                y: 1
                z: 0
            }
            angle: card.hovered ? -24 : -47
            distanceToPlane: 1500
            Behavior on angle {
                NumberAnimation {
                    duration: 210
                    easing.type: Easing.OutCubic
                }
            }
        }

        Item {
            anchors.fill: parent
            layer.enabled: card.captureEnabled
            layer.smooth: true
            layer.effect: MultiEffect {
                shadowEnabled: true
                shadowColor: "#000000"
                shadowOpacity: 0.66
                shadowBlur: 0.76
                shadowHorizontalOffset: -7
                shadowVerticalOffset: 9
            }

            ClippingRectangle {
                anchors.fill: parent
                color: card.theme.bg_dark
                border.width: 1
                border.color: Qt.alpha(card.theme.fg, card.hovered ? 0.33 : 0.21)
                contentUnderBorder: true

                Loader {
                    id: preview
                    anchors.fill: parent
                    active: card.captureEnabled && Boolean(card.window?.wayland)
                    sourceComponent: ScreencopyView {
                        captureSource: card.window?.wayland ?? null
                        constraintSize: Qt.size(Math.ceil(width), Math.ceil(height))
                        paintCursor: false
                        live: true
                    }
                }

                Text {
                    anchors.centerIn: parent
                    width: parent.width - 12
                    visible: !card.previewReady
                    text: (card.appId.startsWith("chrome-") ? card.desktopEntry?.name : "") || card.client?.title || card.window?.wayland?.title || card.appId
                    textFormat: Text.PlainText
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 11
                    color: card.theme.fg
                }

                Rectangle {
                    anchors.fill: parent
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop {
                            position: 0
                            color: Qt.alpha(card.theme.bg_dark, card.hovered ? 0.07 : 0.21)
                        }
                        GradientStop {
                            position: 0.7
                            color: "transparent"
                        }
                        GradientStop {
                            position: 1
                            color: Qt.alpha(card.theme.fg, 0.08)
                        }
                    }
                }
            }
        }
    }

    Image {
        id: appIcon
        anchors.right: parent.right
        anchors.rightMargin: 7
        y: plane.y + plane.height - height + 8
        width: 34
        height: width
        z: 2
        source: card.appIcon
        sourceSize: Qt.size(64, 64)
        fillMode: Image.PreserveAspectFit
        mipmap: true
    }

    Rectangle {
        anchors.right: appIcon.left
        anchors.rightMargin: -3
        anchors.verticalCenter: appIcon.verticalCenter
        anchors.verticalCenterOffset: 4
        width: Math.max(22, workspaceNumber.implicitWidth + 10)
        height: 19
        z: 1
        color: card.theme.popupBgColor
        border.color: Qt.alpha(card.theme.accent, card.hovered ? 0.65 : 0.32)

        Text {
            id: workspaceNumber
            anchors.centerIn: parent
            text: card.workspace
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 11
            color: card.theme.accent
        }
    }

    MouseArea {
        id: hit
        anchors.fill: parent
        hoverEnabled: true
        z: 3
        cursorShape: Qt.PointingHandCursor
        onClicked: card.chosen()
    }
}
