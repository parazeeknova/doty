import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    property string cpuName: ""
    property int cpuUsage: 0
    property int cpuTemp: 0
    property double cpuFreq: 0
    property double cpuPower: 0
    property string gpuName: ""
    property int gpuUsage: 0
    property int gpuTemp: 0
    property double gpuPower: 0
    property int gpuMemUsed: 0
    property int gpuMemTotal: 0
    property string ramName: ""
    property string ramSpeed: ""
    property double ramTotal: 0
    property double ramUsed: 0
    property int ramUsage: ramTotal > 0 ? Math.round((ramUsed / ramTotal) * 100) : 0
    // Disk properties - NVMe 0 (Samsung)
    property string disk0Name: ""
    property double disk0ReadRate: 0
    property double disk0WriteRate: 0
    property double disk0TotalGb: 0
    property double disk0UsedGb: 0
    property double disk0FreeGb: 0
    property int disk0UsagePct: 0
    // Disk properties - NVMe 1 (Crucial)
    property string disk1Name: ""
    property double disk1ReadRate: 0
    property double disk1WriteRate: 0
    property double disk1TotalGb: 0
    property double disk1UsedGb: 0
    property double disk1FreeGb: 0
    property int disk1UsagePct: 0

    function centerText(str, width) {
        var pad = width - str.length;
        if (pad <= 0)
            return str.substring(0, width);

        var left = Math.floor(pad / 2);
        var right = pad - left;
        return " ".repeat(left) + str + " ".repeat(right);
    }

    function formatLabelVal(label, valStr, unit, width) {
        var contentWidth = width - 2;
        var pad = contentWidth - label.length - valStr.length - unit.length;
        if (pad < 0)
            pad = 0;

        return " " + label + " ".repeat(pad) + valStr + unit + " ";
    }

    property bool centerPinMode: Quickshell.env("QS_CENTER_PIN") === "1"

    signal requestClose()

    IpcHandler {
        target: "sysmon_popup"

        function close() {
            root.requestClose();
        }
    }

    Theme {
        id: theme
    }

    Process {
        id: checkStatusProc

        command: [root.homeDir + "/.config/quickshell/sysmon_popup/get_sysmon_status"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    root.cpuName = data.cpu_name || "CPU";
                    root.cpuUsage = data.cpu_usage || 0;
                    root.cpuTemp = data.cpu_temp || 0;
                    root.cpuFreq = data.cpu_freq || 0;
                    root.cpuPower = data.cpu_power || 0;
                    root.gpuName = data.gpu_name || "GPU";
                    root.gpuUsage = data.gpu_usage || 0;
                    root.gpuTemp = data.gpu_temp || 0;
                    root.gpuPower = data.gpu_power || 0;
                    root.gpuMemUsed = data.gpu_mem_used || 0;
                    root.gpuMemTotal = data.gpu_mem_total || 0;
                    root.ramName = data.ram_name || "DDR";
                    root.ramSpeed = data.ram_speed || "N/A";
                    root.ramTotal = data.ram_total || 0;
                    root.ramUsed = data.ram_used || 0;
                    if (data.disk0) {
                        root.disk0Name = data.disk0.name || "NVMe 0";
                        root.disk0ReadRate = data.disk0.read_rate || 0;
                        root.disk0WriteRate = data.disk0.write_rate || 0;
                        root.disk0TotalGb = data.disk0.total_gb || 0;
                        root.disk0UsedGb = data.disk0.used_gb || 0;
                        root.disk0FreeGb = data.disk0.free_gb || 0;
                        root.disk0UsagePct = data.disk0.usage_pct || 0;
                    }
                    if (data.disk1) {
                        root.disk1Name = data.disk1.name || "NVMe 1";
                        root.disk1ReadRate = data.disk1.read_rate || 0;
                        root.disk1WriteRate = data.disk1.write_rate || 0;
                        root.disk1TotalGb = data.disk1.total_gb || 0;
                        root.disk1UsedGb = data.disk1.used_gb || 0;
                        root.disk1FreeGb = data.disk1.free_gb || 0;
                        root.disk1UsagePct = data.disk1.usage_pct || 0;
                    }
                } catch (e) {
                    console.log("Failed to parse sysmon status: " + e);
                }
            }
        }
    }

    Timer {
        id: pollTimer

        interval: 2000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            if (!checkStatusProc.running)
                checkStatusProc.running = true;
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
                readonly property int cardWidth: 260
                readonly property int cardHeight: mainLayout.implicitHeight + 20
                property real animSlideX: -260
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

                Connections {
                    function onRequestClose() {
                        win.closePopup();
                    }

                    target: root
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
                        to: -Math.max(120, win.cardHeight)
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
                    onCleared: {
                        win.closePopup();
                    }
                }

                // Full-bar seam lines extending from popup corners along the bar edge
                Rectangle {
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

                    x: theme.floatingMode ? (root.centerPinMode ? Math.round((parent.width - win.cardWidth) / 2) : (parent.width - win.cardWidth - win.endStub)) : 1
                    y: theme.floatingMode ? 1 : (root.centerPinMode ? Math.round((parent.height - win.cardHeight) / 2) : (parent.height - win.cardHeight - win.endStub))
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Rectangle {
                        width: parent.width + (theme.floatingMode ? 0 : 1)
                        height: parent.height + (theme.floatingMode ? 1 : 0)
                        x: theme.floatingMode ? 0 : (win.animSlideX - 1)
                        y: theme.floatingMode ? (win.animSlideY - 1) : 0
                        opacity: win.animOpacity
                        color: theme.popupBgColor
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        antialiasing: false
                        focus: true
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Escape)
                            win.closePopup();
                    }
                    Component.onCompleted: {
                        forceActiveFocus();
                    }

                    Column {
                        id: mainLayout

                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.margins: 10
                        spacing: 8

                        // Top bar
                        Item {
                            width: parent.width
                            height: 14

                            Text {
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                text: "System Monitor"
                                color: theme.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 9
                                font.bold: true
                                renderType: Text.NativeRendering
                            }

                            Text {
                                id: btnBtop

                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: "launch btop"
                                color: theme.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 9
                                renderType: Text.NativeRendering

                                MouseArea {
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onEntered: btnBtop.color = theme.accent
                                    onExited: btnBtop.color = theme.accent
                                    onClicked: {
                                        Quickshell.execDetached(["hyprctl", "dispatch", 'hl.dsp.exec_cmd("[float;size 55% 65%;center] kitty --title btop btop --force-utf")']);
                                        win.closePopup();
                                    }
                                }
                            }
                        }

                        // --- HARDWARE MONITORS ---
                        Column {
                            spacing: 0
                            width: parent.width

                            Row {
                                width: parent.width
                                spacing: 0

                                // CPU Column (Left)
                                Column {
                                    width: parent.width / 2
                                    spacing: 0
                                    anchors.verticalCenter: parent.verticalCenter

                                    Text {
                                        text: " CPU: " + root.cpuName
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                        leftPadding: 4
                                    }

                                    Text {
                                        text: "┏━━━━━━━━━━━━━━━━━┓\n" + "┃" + root.formatLabelVal("usage:", String(root.cpuUsage), "%", 17) + "┃\n" + "┃" + root.formatLabelVal("temp:", String(root.cpuTemp), "°C", 17) + "┃\n" + "┃" + root.formatLabelVal("freq:", root.cpuFreq.toFixed(2), "GHz", 17) + "┃\n" + "┃" + root.formatLabelVal("power:", root.cpuPower.toFixed(1), "W", 17) + "┃\n" + "┗━━━━━━━━━━━━━━━━━┛"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: false
                                        lineHeight: 1.15
                                        horizontalAlignment: Text.AlignHCenter
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        renderType: Text.NativeRendering
                                    }
                                }

                                // GPU Column (Right)
                                Column {
                                    width: parent.width / 2
                                    spacing: 0
                                    anchors.verticalCenter: parent.verticalCenter

                                    Text {
                                        text: "󰢮 GPU: " + root.gpuName
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                        leftPadding: 4
                                    }

                                    Text {
                                        text: "┏━━━━━━━━━━━━━━━━━┓\n" + "┃" + root.formatLabelVal("usage:", String(root.gpuUsage), "%", 17) + "┃\n" + "┃" + root.formatLabelVal("temp:", String(root.gpuTemp), "°C", 17) + "┃\n" + "┃" + root.formatLabelVal("used:", String(root.gpuMemUsed), "M", 17) + "┃\n" + "┃" + root.formatLabelVal("power:", root.gpuPower.toFixed(1), "W", 17) + "┃\n" + "┗━━━━━━━━━━━━━━━━━┛"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: false
                                        lineHeight: 1.15
                                        horizontalAlignment: Text.AlignHCenter
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        renderType: Text.NativeRendering
                                    }
                                }
                            }

                            // 󰍛 MEM
                            Text {
                                text: "󰍛 MEM: Micron Crucial CT2K16G48C40S5"
                                color: theme.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 9
                                font.bold: true
                                renderType: Text.NativeRendering
                            }

                            Text {
                                text: "┏━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┓\n" + "┃" + root.formatLabelVal("type:", root.ramName, "", 18) + " " + root.formatLabelVal("speed:", root.ramSpeed, "", 18) + "┃\n" + "┃" + root.formatLabelVal("ram:", (root.ramUsed.toFixed(2) + "/" + root.ramTotal.toFixed(2)), "G", 18) + " " + root.formatLabelVal("usg:", String(root.ramUsage), "%", 18) + "┃\n" + "┗━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━┛"
                                color: theme.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 9
                                font.bold: false
                                lineHeight: 1.15
                                horizontalAlignment: Text.AlignHCenter
                                anchors.horizontalCenter: parent.horizontalCenter
                                renderType: Text.NativeRendering
                            }

                            // 󰋊 DISKS
                            Text {
                                text: "󰋊 DISKS"
                                color: theme.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 9
                                font.bold: true
                                renderType: Text.NativeRendering
                                topPadding: 4
                            }

                            Row {
                                width: parent.width
                                spacing: 0

                                Column {
                                    width: parent.width / 2
                                    spacing: 0

                                    Text {
                                        text: root.disk0Name
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                        leftPadding: 4
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }

                                    Text {
                                        text: "┏━━━━━━━━━━━━━━━━━┓\n" + "┃" + root.formatLabelVal("R:", root.disk0ReadRate.toFixed(1), "M/s", 17) + "┃\n" + "┃" + root.formatLabelVal("W:", root.disk0WriteRate.toFixed(1), "M/s", 17) + "┃\n" + "┃" + root.formatLabelVal("total:", root.disk0TotalGb.toFixed(0), "G", 17) + "┃\n" + "┃" + root.formatLabelVal("used:", root.disk0UsedGb.toFixed(0), "G", 17) + "┃\n" + "┃" + root.formatLabelVal("free:", root.disk0FreeGb.toFixed(0), "G", 17) + "┃\n" + "┃" + root.formatLabelVal("usg:", String(root.disk0UsagePct), "%", 17) + "┃\n" + "┗━━━━━━━━━━━━━━━━━┛"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: false
                                        lineHeight: 1.15
                                        horizontalAlignment: Text.AlignHCenter
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        renderType: Text.NativeRendering
                                    }
                                }

                                Column {
                                    width: parent.width / 2
                                    spacing: 0

                                    Text {
                                        text: root.disk1Name
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                        leftPadding: 4
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }

                                    Text {
                                        text: "┏━━━━━━━━━━━━━━━━━┓\n" + "┃" + root.formatLabelVal("R:", root.disk1ReadRate.toFixed(1), "M/s", 17) + "┃\n" + "┃" + root.formatLabelVal("W:", root.disk1WriteRate.toFixed(1), "M/s", 17) + "┃\n" + "┃" + root.formatLabelVal("total:", root.disk1TotalGb.toFixed(0), "G", 17) + "┃\n" + "┃" + root.formatLabelVal("used:", root.disk1UsedGb.toFixed(0), "G", 17) + "┃\n" + "┃" + root.formatLabelVal("free:", root.disk1FreeGb.toFixed(0), "G", 17) + "┃\n" + "┃" + root.formatLabelVal("usg:", String(root.disk1UsagePct), "%", 17) + "┃\n" + "┗━━━━━━━━━━━━━━━━━┛"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: false
                                        lineHeight: 1.15
                                        horizontalAlignment: Text.AlignHCenter
                                        anchors.horizontalCenter: parent.horizontalCenter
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
