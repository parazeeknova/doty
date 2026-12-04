pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    property int selectedIndex: -1
    property bool hibernateAvailable: false
    readonly property var items: [
        {
            "icon": "󰌾",
            "label": "lock",
            "action": "lock"
        },
        {
            "icon": "󰒲",
            "label": "sleep",
            "action": "sleep"
        },
        {
            "icon": "󰋊",
            "label": "hibernate",
            "action": "hibernate"
        },
        {
            "icon": "󰑐",
            "label": "reboot",
            "action": "reboot"
        },
        {
            "icon": "󰐥",
            "label": "poweroff",
            "action": "poweroff"
        },
        {
            "icon": "󰈆",
            "label": "logout",
            "action": "logout"
        }
    ].filter(item => item.action !== "hibernate" || root.hibernateAvailable)
    readonly property string fontName: "FiraCode Nerd Font"

    signal requestClose

    function executeAction(action) {
        Quickshell.execDetached([root.homeDir + "/.config/quickshell/power_popup/wabi_power", action]);
        root.requestClose();
    }

    function actionColor(action) {
        const sat = theme.accent.hslSaturation > 0 ? Math.max(0.45, Math.min(0.75, theme.accent.hslSaturation)) : 0.55;
        const light = Math.max(0.62, Math.min(0.76, theme.accent.hslLightness || 0.68));
        switch (action) {
        case "lock":
            return theme.accent;
        case "sleep":
            return Qt.hsla(0.60, sat, light, 1);
        case "hibernate":
            return theme.tertiary;
        case "reboot":
            return Qt.hsla(0.07, sat, light, 1);
        case "poweroff":
            return theme.error;
        case "logout":
            return Qt.hsla(0.77, sat, light, 1);
        default:
            return theme.accent;
        }
    }

    Theme {
        id: theme
    }

    Process {
        command: [root.homeDir + "/.config/quickshell/power_popup/wabi_power", "can-hibernate"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: root.hibernateAvailable = text.trim() === "true"
        }
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        target: "power_popup"
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win

                required property var modelData
                property bool isClosing: false
                readonly property int pad: 8
                readonly property int tileSpacing: 6
                readonly property int count: Math.max(1, root.items.length)
                readonly property int maxAxis: (theme.floatingMode ? modelData.width : modelData.height) - 48
                readonly property int tileSize: Math.max(52, Math.min(74, Math.floor((maxAxis - 2 * pad - (count - 1) * tileSpacing) / count)))
                readonly property int stripSpan: count * tileSize + (count - 1) * tileSpacing
                readonly property int cardWidth: (theme.floatingMode ? stripSpan : tileSize) + 2 * pad + (theme.floatingMode ? 2 : 1)
                readonly property int cardHeight: (theme.floatingMode ? tileSize : stripSpan) + 2 * pad + (theme.floatingMode ? 1 : 2)
                property real animSlideX: -cardWidth
                property real animSlideY: -cardHeight
                property real animProgress: 0
                property real animOpacity: 0

                function closePopup() {
                    if (isClosing)
                        return;

                    isClosing = true;
                    introAnim.stop();
                    exitAnim.start();
                }

                function moveSelection(delta) {
                    const len = root.items.length;
                    if (len <= 0)
                        return;
                    if (root.selectedIndex < 0) {
                        root.selectedIndex = delta > 0 ? 0 : len - 1;
                        return;
                    }
                    root.selectedIndex = (root.selectedIndex + delta + len) % len;
                }

                screen: modelData
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: true
                color: "transparent"
                implicitWidth: cardWidth + (theme.floatingMode ? 0 : 1)
                implicitHeight: cardHeight + (theme.floatingMode ? 1 : 0)

                Component.onCompleted: {
                    win.animSlideX = -win.cardWidth;
                    win.animSlideY = -win.cardHeight;
                    introAnim.start();
                    mainContainer.forceActiveFocus();
                }

                Connections {
                    function onRequestClose() {
                        win.closePopup();
                    }

                    target: root
                }

                anchors {
                    left: true
                    top: true
                    bottom: !theme.floatingMode
                    right: theme.floatingMode
                }

                margins {
                    bottom: theme.floatingMode ? 0 : 2
                    top: theme.floatingMode ? 19 : 2
                    left: theme.floatingMode ? 2 : 23
                    right: theme.floatingMode ? 2 : 0
                }

                mask: Region {
                    item: cardViewport
                }

                ParallelAnimation {
                    id: introAnim

                    NumberAnimation {
                        target: win
                        property: "animSlideX"
                        from: -win.cardWidth
                        to: 0
                        duration: 180
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animSlideY"
                        from: -win.cardHeight
                        to: 0
                        duration: 180
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animProgress"
                        from: 0
                        to: 1
                        duration: 220
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animOpacity"
                        from: 0
                        to: 1
                        duration: 140
                        easing.type: Easing.OutCubic
                    }
                }

                ParallelAnimation {
                    id: exitAnim

                    onStopped: Qt.quit()

                    NumberAnimation {
                        target: win
                        property: "animSlideX"
                        from: 0
                        to: -win.cardWidth
                        duration: 140
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animSlideY"
                        from: 0
                        to: -win.cardHeight
                        duration: 140
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animProgress"
                        from: 1
                        to: 0
                        duration: 150
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animOpacity"
                        from: 1
                        to: 0
                        duration: 120
                        easing.type: Easing.InCubic
                    }
                }

                HyprlandFocusGrab {
                    active: !win.isClosing
                    windows: [win]
                    onCleared: win.closePopup()
                }

                Bar.BarAttachment {
                    id: barAttachment
                    screenName: win.screen?.name ?? ""
                }

                // Full-bar seam lines extending from popup corners along the bar edge
                Rectangle {
                    visible: barAttachment.expanded
                    readonly property real fullLen: Math.max(0, theme.floatingMode ? (cardViewport.x + 1) : (cardViewport.y + 1))
                    readonly property real curLen: fullLen * win.animProgress

                    x: theme.floatingMode ? (cardViewport.x + 1 - curLen) : 0
                    y: theme.floatingMode ? 0 : (cardViewport.y + 1 - curLen)
                    width: theme.floatingMode ? curLen : 1
                    height: theme.floatingMode ? 1 : curLen
                    color: theme.accent
                    opacity: win.animOpacity
                }

                Rectangle {
                    visible: barAttachment.expanded
                    readonly property real startPos: theme.floatingMode ? (cardViewport.x + cardViewport.width - 1) : (cardViewport.y + cardViewport.height - 1)
                    readonly property real fullLen: Math.max(0, (theme.floatingMode ? parent.width : parent.height) - startPos)
                    readonly property real curLen: fullLen * win.animProgress

                    x: theme.floatingMode ? startPos : 0
                    y: theme.floatingMode ? 0 : startPos
                    width: theme.floatingMode ? curLen : 1
                    height: theme.floatingMode ? 1 : curLen
                    color: theme.accent
                    opacity: win.animOpacity
                }

                Item {
                    id: cardViewport

                    x: theme.floatingMode ? Math.round((parent.width - win.cardWidth) / 2) : 1
                    y: theme.floatingMode ? 1 : Math.round((parent.height - win.cardHeight) / 2)
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Rectangle {
                        id: mainContainer

                        x: theme.floatingMode ? 0 : (win.animSlideX - (barAttachment.expanded ? 1 : 0))
                        y: theme.floatingMode ? (win.animSlideY - (barAttachment.expanded ? 1 : 0)) : 0
                        width: parent.width + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        height: parent.height + (theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        opacity: win.animOpacity
                        color: theme.popupBgColor
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        focus: true

                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                win.closePopup();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Left) {
                                win.moveSelection(-1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Right) {
                                win.moveSelection(1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                                if (root.selectedIndex >= 0 && root.selectedIndex < root.items.length)
                                    root.executeAction(root.items[root.selectedIndex].action);
                                event.accepted = true;
                            }
                        }

                        GridLayout {
                            id: actionsGrid

                            anchors.fill: parent
                            anchors.margins: win.pad + 1
                            columns: theme.floatingMode ? win.count : 1
                            rows: theme.floatingMode ? 1 : win.count
                            columnSpacing: win.tileSpacing
                            rowSpacing: win.tileSpacing

                            Repeater {
                                model: root.items

                                delegate: Rectangle {
                                    id: actionTile

                                    required property var modelData
                                    required property int index
                                    readonly property bool isSelected: root.selectedIndex === index
                                    readonly property color tileColor: root.actionColor(modelData.action)

                                    Layout.preferredWidth: win.tileSize
                                    Layout.preferredHeight: win.tileSize
                                    radius: 0
                                    color: isSelected ? Qt.alpha(tileColor, 0.20) : Qt.alpha(theme.bg_dark, 0.55)
                                    border.width: 1
                                    border.color: isSelected ? tileColor : Qt.alpha(theme.accent, 0.25)

                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 120
                                        }
                                    }

                                    Behavior on border.color {
                                        ColorAnimation {
                                            duration: 120
                                        }
                                    }

                                    Column {
                                        anchors.centerIn: parent
                                        spacing: 6

                                        Text {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: actionTile.modelData.icon
                                            color: actionTile.isSelected ? actionTile.tileColor : theme.accent
                                            font.family: root.fontName
                                            font.pixelSize: Math.round(win.tileSize * 0.32)
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                }
                                            }
                                        }

                                        Text {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: actionTile.modelData.label
                                            color: actionTile.isSelected ? actionTile.tileColor : Qt.alpha(theme.accent, 0.85)
                                            font.family: root.fontName
                                            font.pixelSize: 9
                                            font.bold: actionTile.isSelected
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                }
                                            }
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onEntered: root.selectedIndex = actionTile.index
                                        onExited: {
                                            if (root.selectedIndex === actionTile.index)
                                                root.selectedIndex = -1;
                                        }
                                        onClicked: root.executeAction(actionTile.modelData.action)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
