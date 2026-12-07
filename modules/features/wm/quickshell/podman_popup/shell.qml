import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    property var podmanData: ({
            "containers": [],
            "images": [],
            "networks": []
        })

    signal requestClose

    function refreshStatus() {
        checkStatusProc.running = false;
        checkStatusProc.running = true;
    }

    function runAction(action, containerId) {
        Quickshell.execDetached(["podman", action, containerId]);
        actionRefreshTimer.restart();
    }

    Component.onCompleted: {
        root.refreshStatus();
    }

    Theme {
        id: theme
    }

    Timer {
        id: actionRefreshTimer

        interval: 500
        repeat: false
        onTriggered: root.refreshStatus()
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        target: "podman_popup"
    }

    // Process to run the Rust helper
    Process {
        id: checkStatusProc

        command: [root.homeDir + "/.config/quickshell/podman_popup/get_podman_status"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    root.podmanData = data;
                } catch (e) {
                    console.log("Failed to parse Podman status: " + e);
                }
            }
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: 240
                readonly property int cardHeight: Math.min(500, mainContent.implicitHeight + 20)
                property real animSlideX: -240
                property real animSlideY: -360
                property real animProgress: 0
                property real animOpacity: 0

                function closePopup() {
                    if (isClosing)
                        return;

                    isClosing = true;
                    exitAnim.start();
                }

                screen: modelData
                color: "transparent"
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: true
                implicitWidth: cardWidth + 1
                implicitHeight: theme.floatingMode ? (cardHeight + 1) : (cardHeight + 2 * endStub)
                Component.onCompleted: {
                    win.animSlideX = -win.cardWidth;
                    win.animSlideY = -Math.max(120, win.cardHeight);
                    introAnim.start();
                }

                // Refresh every 5 seconds when open
                Timer {
                    interval: 5000
                    repeat: true
                    running: win.visible && !win.isClosing
                    onTriggered: root.refreshStatus()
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

                // Slide-in + fade-in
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
                        from: -Math.max(120, win.cardHeight)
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

                // Slide-out + fade-out
                ParallelAnimation {
                    id: exitAnim

                    onStopped: Qt.quit()

                    NumberAnimation {
                        target: win
                        property: "animSlideX"
                        from: 0
                        to: -win.cardWidth
                        duration: 130
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animSlideY"
                        from: 0
                        to: -Math.max(120, win.cardHeight)
                        duration: 130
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
                    onCleared: {
                        win.closePopup();
                    }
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

                    x: theme.floatingMode ? (parent.width - win.cardWidth - win.endStub) : 1
                    y: theme.floatingMode ? 1 : Math.round((parent.height - win.cardHeight) / 2)
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    // Main Popup Panel
                    Rectangle {
                        x: theme.floatingMode ? 0 : (win.animSlideX - (barAttachment.expanded ? 1 : 0))
                        y: theme.floatingMode ? (win.animSlideY - (barAttachment.expanded ? 1 : 0)) : 0
                        width: parent.width + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        height: parent.height + (theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        opacity: win.animOpacity
                        color: theme.popupBgColor // Matching background color of other popups
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        focus: true
                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape)
                                win.closePopup();
                        }
                        Component.onCompleted: {
                            forceActiveFocus();
                        }

                        // Content Layout
                        ColumnLayout {
                            id: mainContent

                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 6

                            // Title (No icon, clean)
                            RowLayout {
                                Layout.fillWidth: true

                                Text {
                                    text: "Podman Containers"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }

                                Item {
                                    Layout.fillWidth: true
                                }

                                Text {
                                    text: "󰑐"
                                    color: refreshMouse.containsMouse ? theme.accent : "#a89984"
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 9
                                    renderType: Text.NativeRendering

                                    MouseArea {
                                        id: refreshMouse

                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onClicked: root.refreshStatus()
                                    }
                                }
                            }

                            // Scrollable section for data
                            ScrollView {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                ScrollBar.vertical.policy: ScrollBar.AsNeeded

                                ColumnLayout {
                                    width: parent.width
                                    spacing: 10

                                    // SECTION 1: CONTAINERS
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        Text {
                                            text: "Containers"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 9
                                            font.bold: false
                                            renderType: Text.NativeRendering
                                        }

                                        Repeater {
                                            model: root.podmanData.containers

                                            delegate: Item {
                                                Layout.fillWidth: true
                                                implicitHeight: containerDetails.implicitHeight

                                                MouseArea {
                                                    id: hoverArea

                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                }

                                                ColumnLayout {
                                                    id: containerDetails

                                                    anchors.fill: parent
                                                    spacing: 0

                                                    RowLayout {
                                                        Layout.fillWidth: true
                                                        spacing: 4

                                                        Text {
                                                            text: "●"
                                                            color: (modelData.State === "running") ? "#b8bb26" : "#fb4934"
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 8
                                                            renderType: Text.NativeRendering
                                                        }

                                                        Text {
                                                            text: (modelData.Names && modelData.Names.length > 0) ? modelData.Names[0] : "Unnamed"
                                                            color: theme.accent
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 8
                                                            font.bold: true
                                                            elide: Text.ElideRight
                                                            Layout.fillWidth: true
                                                            renderType: Text.NativeRendering
                                                        }
                                                    }

                                                    Text {
                                                        text: "├── img: " + (modelData.Image || "N/A")
                                                        color: "#a89984"
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 8
                                                        elide: Text.ElideRight
                                                        Layout.fillWidth: true
                                                        renderType: Text.NativeRendering
                                                    }

                                                    Text {
                                                        text: ((modelData.Ports && modelData.Ports.length > 0) || hoverArea.containsMouse) ? "├── stat: " + (modelData.Status || "N/A") : "└── stat: " + (modelData.Status || "N/A")
                                                        color: "#a89984"
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 8
                                                        elide: Text.ElideRight
                                                        Layout.fillWidth: true
                                                        renderType: Text.NativeRendering
                                                    }

                                                    Text {
                                                        visible: modelData.Ports && modelData.Ports.length > 0
                                                        text: {
                                                            const ports = (modelData.Ports ?? []).map(port => {
                                                                const host = port.host_port ?? port.hostPort;
                                                                const container = port.container_port ?? port.containerPort;
                                                                return host ? host + "->" + container : String(container);
                                                            });
                                                            return (hoverArea.containsMouse ? "├── ports: " : "└── ports: ") + ports.join(", ");
                                                        }
                                                        color: theme.accent
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 8
                                                        elide: Text.ElideRight
                                                        Layout.fillWidth: true
                                                        renderType: Text.NativeRendering
                                                    }

                                                    RowLayout {
                                                        visible: hoverArea.containsMouse
                                                        spacing: 6
                                                        Layout.fillWidth: true

                                                        Text {
                                                            text: "└── act:"
                                                            color: theme.secondary
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 8
                                                            renderType: Text.NativeRendering
                                                        }

                                                        Text {
                                                            text: "start"
                                                            color: startMouse.containsMouse ? "#b8bb26" : "#a89984"
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 8
                                                            renderType: Text.NativeRendering

                                                            MouseArea {
                                                                id: startMouse

                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                onClicked: root.runAction("start", modelData.Id)
                                                            }
                                                        }

                                                        Text {
                                                            text: "stop"
                                                            color: stopMouse.containsMouse ? "#fb4934" : "#a89984"
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 8
                                                            renderType: Text.NativeRendering

                                                            MouseArea {
                                                                id: stopMouse

                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                onClicked: root.runAction("stop", modelData.Id)
                                                            }
                                                        }

                                                        Text {
                                                            property string actName: (modelData.State === "paused") ? "unpause" : "pause"

                                                            text: actName
                                                            color: pauseMouse.containsMouse ? "#fe8019" : "#a89984"
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 8
                                                            renderType: Text.NativeRendering

                                                            MouseArea {
                                                                id: pauseMouse

                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                onClicked: root.runAction(parent.actName, modelData.Id)
                                                            }
                                                        }

                                                        Text {
                                                            text: "delete"
                                                            color: deleteMouse.containsMouse ? "#fb4934" : "#a89984"
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 8
                                                            renderType: Text.NativeRendering

                                                            MouseArea {
                                                                id: deleteMouse

                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                onClicked: root.runAction("rm", modelData.Id)
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        Text {
                                            visible: !root.podmanData.containers || root.podmanData.containers.length === 0
                                            text: " └── none"
                                            color: theme.secondary
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    // SECTION 2: NETWORKS
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        Text {
                                            text: "Networks"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 9
                                            font.bold: false
                                            renderType: Text.NativeRendering
                                        }

                                        Repeater {
                                            model: root.podmanData.networks

                                            delegate: ColumnLayout {
                                                Layout.fillWidth: true
                                                spacing: 0

                                                Text {
                                                    text: "├─ " + (modelData.name || "N/A") + " (" + (modelData.driver || "N/A") + ")"
                                                    color: theme.accent
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 8
                                                    elide: Text.ElideRight
                                                    Layout.fillWidth: true
                                                    renderType: Text.NativeRendering
                                                }

                                                Text {
                                                    text: "└─ iface: " + (modelData.network_interface || "N/A") + " | " + ((modelData.subnets && modelData.subnets.length > 0) ? modelData.subnets[0].subnet : "N/A")
                                                    color: "#a89984"
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 8
                                                    elide: Text.ElideRight
                                                    Layout.fillWidth: true
                                                    renderType: Text.NativeRendering
                                                }
                                            }
                                        }

                                        Text {
                                            visible: !root.podmanData.networks || root.podmanData.networks.length === 0
                                            text: " └── none"
                                            color: theme.secondary
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    // SECTION 3: IMAGES
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2

                                        Text {
                                            text: "Images"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 9
                                            font.bold: false
                                            renderType: Text.NativeRendering
                                        }

                                        Repeater {
                                            model: root.podmanData.images

                                            delegate: ColumnLayout {
                                                Layout.fillWidth: true
                                                spacing: 0

                                                Text {
                                                    text: "├─ " + ((modelData.Names && modelData.Names.length > 0) ? modelData.Names[0] : "Unnamed Image")
                                                    color: theme.accent
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 8
                                                    font.bold: true
                                                    elide: Text.ElideRight
                                                    Layout.fillWidth: true
                                                    renderType: Text.NativeRendering
                                                }

                                                Text {
                                                    text: "└─ size: " + (modelData.Size ? (modelData.Size / (1024 * 1024)).toFixed(1) + " MB" : "N/A") + " | " + (modelData.CreatedAt || "N/A")
                                                    color: "#a89984"
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 8
                                                    elide: Text.ElideRight
                                                    Layout.fillWidth: true
                                                    renderType: Text.NativeRendering
                                                }
                                            }
                                        }

                                        Text {
                                            visible: !root.podmanData.images || root.podmanData.images.length === 0
                                            text: " └── none"
                                            color: theme.secondary
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            renderType: Text.NativeRendering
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
}
