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
    property string currentState: ""
    property int selectedIndex: -1
    readonly property var options: [
        {
            "icon": "󰖚",
            "label": "auto",
            "key": "auto",
            "temp": ""
        },
        {
            "icon": "󰖨",
            "label": "off",
            "key": "off",
            "temp": ""
        },
        {
            "icon": "󰃠",
            "label": "default",
            "key": "default",
            "temp": "6000k"
        },
        {
            "icon": "󰖛",
            "label": "sunset",
            "key": "sunset",
            "temp": "4500k"
        },
        {
            "icon": "󰖔",
            "label": "night",
            "key": "night",
            "temp": "3500k"
        },
        {
            "icon": "",
            "label": "midnight",
            "key": "midnight",
            "temp": "2500k"
        }
    ]
    readonly property string fontName: "FiraCode Nerd Font"

    signal requestClose

    function applyOption(key) {
        var stateFile = root.homeDir + "/.config/hypr/sunset.state";
        var confFile = root.homeDir + "/.config/hypr/hyprsunset.conf";
        var osdctl = root.homeDir + "/.config/quickshell/osd/bin/osdctl";
        switch (key) {
        case "off":
            Quickshell.execDetached(["sh", "-c", "> " + confFile + " && killall hyprsunset; sleep 0.1; hyprsunset -i && echo -n 'Off' > " + stateFile + " && " + osdctl + " show 'sunset off' info 1200"]);
            break;
        case "sunset":
            Quickshell.execDetached(["sh", "-c", "> " + confFile + " && killall hyprsunset; sleep 0.1; hyprsunset -t 4500 && echo -n 'Sunset' > " + stateFile + " && " + osdctl + " show 'sunset 4500k' info 1200"]);
            break;
        case "night":
            Quickshell.execDetached(["sh", "-c", "> " + confFile + " && killall hyprsunset; sleep 0.1; hyprsunset -t 3500 && echo -n 'Night' > " + stateFile + " && " + osdctl + " show 'sunset 3500k' info 1200"]);
            break;
        case "midnight":
            Quickshell.execDetached(["sh", "-c", "> " + confFile + " && killall hyprsunset; sleep 0.1; hyprsunset -t 2500 && echo -n 'Midnight' > " + stateFile + " && " + osdctl + " show 'sunset 2500k' info 1200"]);
            break;
        case "default":
            Quickshell.execDetached(["sh", "-c", "> " + confFile + " && killall hyprsunset; sleep 0.1; hyprsunset -t 6000 && echo -n 'Default' > " + stateFile + " && " + osdctl + " show 'sunset 6000k' info 1200"]);
            break;
        case "auto":
            var autoConf = "profile {\\n    time = 08:00\\n    identity = true\\n}\\nprofile {\\n    time = 18:00\\n    temperature = 5000\\n}\\nprofile {\\n    time = 22:00\\n    temperature = 4000\\n}\\nprofile {\\n    time = 06:00\\n    temperature = 5000\\n}\\n";
            Quickshell.execDetached(["sh", "-c", "printf '" + autoConf + "' > " + confFile + " && killall hyprsunset; sleep 0.1; hyprsunset && echo -n 'Auto' > " + stateFile + " && HOUR=$(date +%H) && if [ $HOUR -ge 22 ] || [ $HOUR -lt 6 ]; then " + osdctl + " show 'sunset auto: 4000k' info 1200; elif [ $HOUR -ge 18 ] || [ $HOUR -lt 8 ]; then " + osdctl + " show 'sunset auto: 5000k' info 1200; else " + osdctl + " show 'sunset auto: off' info 1200; fi"]);
            break;
        }
        root.requestClose();
    }

    function optionColor(key) {
        const sat = theme.accent.hslSaturation > 0 ? Math.max(0.45, Math.min(0.75, theme.accent.hslSaturation)) : 0.55;
        const light = Math.max(0.62, Math.min(0.76, theme.accent.hslLightness || 0.68));
        switch (key) {
        case "auto":
            return theme.accent;
        case "off":
            return Qt.hsla(0.56, sat, light, 1);
        case "default":
            return Qt.hsla(0.14, sat, light, 1);
        case "sunset":
            return Qt.hsla(0.08, sat, light, 1);
        case "night":
            return Qt.hsla(0.04, sat, light, 1);
        case "midnight":
            return Qt.hsla(0.99, sat, light, 1);
        default:
            return theme.accent;
        }
    }

    function isOptionCurrent(item) {
        if (!root.currentState)
            return false;
        const cur = root.currentState.toLowerCase();
        return cur === item.label.toLowerCase() || cur === item.key.toLowerCase();
    }

    Component.onCompleted: getStatusProc.running = true

    Theme {
        id: theme
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        target: "sunset_popup"
    }

    Process {
        id: getStatusProc

        command: [root.homeDir + "/.config/quickshell/sunset_popup/get_sunset_status"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    root.currentState = data.current_state || "";
                    for (var i = 0; i < root.options.length; i++) {
                        if (root.isOptionCurrent(root.options[i])) {
                            root.selectedIndex = i;
                            break;
                        }
                    }
                } catch (e) {
                    console.log("Failed to parse sunset status: " + e);
                }
            }
        }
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
                readonly property int count: Math.max(1, root.options.length)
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
                    const len = root.options.length;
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
                                if (root.selectedIndex >= 0 && root.selectedIndex < root.options.length)
                                    root.applyOption(root.options[root.selectedIndex].key);
                                event.accepted = true;
                            }
                        }

                        GridLayout {
                            id: optionsGrid

                            anchors.fill: parent
                            anchors.margins: win.pad + 1
                            columns: theme.floatingMode ? win.count : 1
                            rows: theme.floatingMode ? 1 : win.count
                            columnSpacing: win.tileSpacing
                            rowSpacing: win.tileSpacing

                            Repeater {
                                model: root.options

                                delegate: Rectangle {
                                    id: optionTile

                                    required property var modelData
                                    required property int index
                                    readonly property bool isSelected: root.selectedIndex === index
                                    readonly property bool isCurrent: root.isOptionCurrent(modelData)
                                    readonly property color tileColor: root.optionColor(modelData.key)

                                    Layout.preferredWidth: win.tileSize
                                    Layout.preferredHeight: win.tileSize
                                    radius: 0
                                    color: isSelected ? Qt.alpha(tileColor, 0.20) : (isCurrent ? Qt.alpha(tileColor, 0.10) : Qt.alpha(theme.bg_dark, 0.55))
                                    border.width: 1
                                    border.color: isSelected ? tileColor : (isCurrent ? Qt.alpha(tileColor, 0.65) : Qt.alpha(theme.accent, 0.25))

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

                                    Rectangle {
                                        visible: optionTile.isCurrent
                                        anchors.top: parent.top
                                        anchors.right: parent.right
                                        anchors.margins: 4
                                        width: 4
                                        height: 4
                                        radius: 0
                                        color: optionTile.tileColor
                                    }

                                    Column {
                                        anchors.centerIn: parent
                                        spacing: optionTile.modelData.temp ? 3 : 6

                                        Text {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: optionTile.modelData.icon
                                            color: (optionTile.isSelected || optionTile.isCurrent) ? optionTile.tileColor : theme.accent
                                            font.family: root.fontName
                                            font.pixelSize: Math.round(win.tileSize * 0.30)
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                }
                                            }
                                        }

                                        Text {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: optionTile.modelData.label
                                            color: (optionTile.isSelected || optionTile.isCurrent) ? optionTile.tileColor : Qt.alpha(theme.accent, 0.85)
                                            font.family: root.fontName
                                            font.pixelSize: 9
                                            font.bold: optionTile.isSelected || optionTile.isCurrent
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                }
                                            }
                                        }

                                        Text {
                                            visible: optionTile.modelData.temp !== ""
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: optionTile.modelData.temp
                                            color: (optionTile.isSelected || optionTile.isCurrent) ? Qt.alpha(optionTile.tileColor, 0.85) : Qt.alpha(theme.secondary, 0.85)
                                            font.family: root.fontName
                                            font.pixelSize: 7
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onEntered: root.selectedIndex = optionTile.index
                                        onExited: {
                                            if (root.selectedIndex === optionTile.index)
                                                root.selectedIndex = -1;
                                        }
                                        onClicked: root.applyOption(optionTile.modelData.key)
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
