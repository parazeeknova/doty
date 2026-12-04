pragma ComponentBehavior: Bound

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

    readonly property int historyDuration: 90000
    readonly property int pollInterval: 2000
    readonly property real openedAt: Date.now()
    readonly property int plotDuration: Math.min(historyDuration, Math.max(12000, Math.ceil((now - openedAt) / pollInterval) * pollInterval))
    readonly property string fontFamily: "FiraCode Nerd Font"
    readonly property bool centerPinMode: Quickshell.env("QS_CENTER_PIN") === "1"
    property var status: ({})
    property var samples: []
    property real now: Date.now()

    readonly property bool gpuAvailable: Boolean(status.gpu_name) || status.gpu_mem_total > 0
    readonly property var disks: [status.disk0, status.disk1].filter(disk => disk && disk.total_gb > 0)

    function percent(value) {
        return typeof value === "number" ? Math.max(0, Math.min(100, value)) : null;
    }

    function sample(data) {
        const time = Date.now();
        const memory = data.ram_total > 0 ? percent(data.ram_used / data.ram_total * 100) : null;
        const network = data.network;
        const previous = status.network;
        const elapsed = (time - now) / 1000;
        const sameInterface = network && previous && network.interface === previous.interface && elapsed > 0;
        const diskRates = [data.disk0, data.disk1].filter(disk => disk && disk.total_gb > 0);
        const sample = {
            time: time,
            cpu: percent(data.cpu_usage),
            memory: memory,
            gpu: (data.gpu_name || data.gpu_mem_total > 0) ? percent(data.gpu_usage) : null,
            temperature: data.cpu_temp > 0 ? data.cpu_temp : null,
            gpuTemperature: data.gpu_temp > 0 ? data.gpu_temp : null,
            download: sameInterface && network.received >= previous.received ? (network.received - previous.received) / elapsed : null,
            upload: sameInterface && network.transmitted >= previous.transmitted ? (network.transmitted - previous.transmitted) / elapsed : null,
            disk: diskRates.length ? diskRates.reduce((total, disk) => total + (disk.read_rate + disk.write_rate) * 1048576, 0) : null
        };
        status = data;
        now = time;
        samples = samples.filter(previous => previous.time >= time - historyDuration).concat([sample]);
    }

    signal requestClose

    IpcHandler {
        target: "sysmon_popup"
        function close() {
            root.requestClose();
        }
    }

    Theme {
        id: systemTheme
    }

    Process {
        id: checkStatusProc
        command: [Qt.resolvedUrl("get_sysmon_status").toString().replace(/^file:\/\//, "")]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.sample(JSON.parse(text));
                } catch (error) {
                    console.warn("Failed to parse sysmon status: " + error);
                }
            }
        }
    }

    Timer {
        interval: root.pollInterval
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            if (!checkStatusProc.running)
                checkStatusProc.running = true;
        }
    }

    component MetricGraph: HistoryGraph {
        theme: systemTheme
        samples: root.samples
        now: root.now
        duration: root.plotDuration
        sampleInterval: root.pollInterval
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        Layout.preferredWidth: 1
        Layout.preferredHeight: 43
    }

    component BentoTile: Control {
        padding: 6
        implicitWidth: implicitContentWidth + leftPadding + rightPadding
        implicitHeight: implicitContentHeight + topPadding + bottomPadding
        Layout.minimumWidth: 0
        Layout.fillWidth: true
        Layout.fillHeight: true

        background: Rectangle {
            color: Qt.alpha(systemTheme.bg_dark, 0.40)
            border.color: Qt.alpha(systemTheme.accent, 0.17)
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win
                WlrLayershell.namespace: systemTheme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: Math.min(456, modelData.width - (systemTheme.floatingMode ? 24 : 46))
                readonly property int cardHeight: Math.min(mainLayout.implicitHeight + 2, modelData.height - 48)
                property real animSlideX: -cardWidth
                property real animSlideY: -cardHeight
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
                implicitHeight: systemTheme.floatingMode ? (cardHeight + 1) : (cardHeight + 2 * endStub)
                Component.onCompleted: {
                    win.animSlideX = -win.cardWidth;
                    win.animSlideY = -Math.max(120, win.cardHeight);
                    introAnim.start();
                }

                anchors {
                    left: true
                    top: true
                    bottom: !systemTheme.floatingMode
                    right: systemTheme.floatingMode
                }

                margins {
                    bottom: systemTheme.floatingMode ? 0 : 2
                    top: systemTheme.floatingMode ? 19 : 2
                    left: systemTheme.floatingMode ? 2 : 23
                    right: systemTheme.floatingMode ? 2 : 0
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

                Bar.BarAttachment {
                    id: barAttachment
                    screenName: win.screen?.name ?? ""
                }

                // Full-bar seam lines extending from popup corners along the bar edge
                Rectangle {
                    visible: barAttachment.expanded
                    readonly property real fullLen: Math.max(0, systemTheme.floatingMode ? (cardViewport.x + 1) : (cardViewport.y + 1))
                    readonly property real curLen: fullLen * win.animProgress

                    x: systemTheme.floatingMode ? (cardViewport.x + 1 - curLen) : 0
                    y: systemTheme.floatingMode ? 0 : (cardViewport.y + 1 - curLen)
                    width: systemTheme.floatingMode ? curLen : 1
                    height: systemTheme.floatingMode ? 1 : curLen
                    color: systemTheme.accent
                    opacity: win.animOpacity
                }

                Rectangle {
                    visible: barAttachment.expanded
                    readonly property real startPos: systemTheme.floatingMode ? (cardViewport.x + cardViewport.width - 1) : (cardViewport.y + cardViewport.height - 1)
                    readonly property real fullLen: Math.max(0, (systemTheme.floatingMode ? parent.width : parent.height) - startPos)
                    readonly property real curLen: fullLen * win.animProgress

                    x: systemTheme.floatingMode ? startPos : 0
                    y: systemTheme.floatingMode ? 0 : startPos
                    width: systemTheme.floatingMode ? curLen : 1
                    height: systemTheme.floatingMode ? 1 : curLen
                    color: systemTheme.accent
                    opacity: win.animOpacity
                }

                Item {
                    id: cardViewport

                    x: systemTheme.floatingMode ? (root.centerPinMode ? Math.round((parent.width - win.cardWidth) / 2) : (parent.width - win.cardWidth - win.endStub)) : 1
                    y: systemTheme.floatingMode ? 1 : (root.centerPinMode ? Math.round((parent.height - win.cardHeight) / 2) : (parent.height - win.cardHeight - win.endStub))
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Rectangle {
                        width: parent.width + (!systemTheme.floatingMode && barAttachment.expanded ? 1 : 0)
                        height: parent.height + (systemTheme.floatingMode && barAttachment.expanded ? 1 : 0)
                        x: systemTheme.floatingMode ? 0 : (win.animSlideX - (barAttachment.expanded ? 1 : 0))
                        y: systemTheme.floatingMode ? (win.animSlideY - (barAttachment.expanded ? 1 : 0)) : 0
                        opacity: win.animOpacity
                        color: systemTheme.popupBgColor
                        border.width: 1
                        border.color: systemTheme.accent
                        radius: 0
                        antialiasing: false
                        focus: true
                        Keys.onEscapePressed: win.closePopup()
                        Component.onCompleted: forceActiveFocus()

                        Flickable {
                            id: scroll
                            anchors.fill: parent
                            anchors.margins: 1
                            clip: true
                            contentWidth: width
                            contentHeight: mainLayout.implicitHeight
                            interactive: contentHeight > height
                            boundsBehavior: Flickable.StopAtBounds

                            ScrollBar.vertical: ScrollBar {
                                policy: ScrollBar.AsNeeded
                                width: 4
                            }

                            ColumnLayout {
                                id: mainLayout
                                width: scroll.width
                                spacing: 5

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    Layout.topMargin: 3
                                    spacing: 7

                                    Text {
                                        text: ""
                                        color: systemTheme.accent
                                        font.family: root.fontFamily
                                        font.pixelSize: 13
                                    }

                                    Text {
                                        text: "Your Computer"
                                        color: systemTheme.accent
                                        font.family: root.fontFamily
                                        font.pixelSize: 11
                                        font.bold: true
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: Math.round(root.plotDuration / 1000) + " s"
                                        horizontalAlignment: Text.AlignRight
                                        color: systemTheme.secondary
                                        font.family: root.fontFamily
                                        font.pixelSize: 9
                                    }

                                    Text {
                                        text: "btop ↗"
                                        color: btopButton.containsMouse ? systemTheme.secondary : systemTheme.accent
                                        font.family: root.fontFamily
                                        font.pixelSize: 10
                                        padding: 4

                                        MouseArea {
                                            id: btopButton
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                Quickshell.execDetached(["hyprctl", "dispatch", 'hl.dsp.exec_cmd("[float;size 55% 65%;center] kitty --title btop btop --force-utf")']);
                                                win.closePopup();
                                            }
                                        }
                                    }
                                }

                                GridLayout {
                                    id: graphGrid
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 6
                                    Layout.rightMargin: 6
                                    Layout.bottomMargin: root.disks.length ? 0 : 6
                                    columns: win.cardWidth >= 370 ? 2 : 1
                                    columnSpacing: 5
                                    rowSpacing: 5

                                    BentoTile {
                                        Layout.preferredWidth: 252

                                        contentItem: ColumnLayout {
                                            spacing: 4

                                            MetricGraph {
                                                Layout.preferredHeight: 59
                                                label: "CPU"
                                                metric: "cpu"
                                                unit: "%"
                                                tone: systemTheme.accent
                                                detail: root.status.cpu_name || ""
                                            }

                                            MetricGraph {
                                                label: "Memory"
                                                metric: "memory"
                                                unit: "%"
                                                tone: systemTheme.secondary
                                                detail: root.status.ram_total > 0 ? root.status.ram_used.toFixed(1) + " / " + root.status.ram_total.toFixed(1) + " GiB" : ""
                                            }
                                        }
                                    }

                                    BentoTile {
                                        Layout.preferredWidth: 180

                                        contentItem: ColumnLayout {
                                            spacing: 4

                                            MetricGraph {
                                                label: "GPU"
                                                metric: "gpu"
                                                unit: "%"
                                                tone: systemTheme.tertiary
                                                visible: root.gpuAvailable
                                                detail: root.status.gpu_name || ""
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Layout.fillHeight: true
                                                spacing: 6

                                                MetricGraph {
                                                    label: "CPU"
                                                    metric: "temperature"
                                                    unit: "°C"
                                                    temperature: true
                                                    tone: root.status.cpu_temp >= 80 ? systemTheme.error : systemTheme.accent
                                                }

                                                MetricGraph {
                                                    label: "GPU"
                                                    metric: "gpuTemperature"
                                                    unit: "°C"
                                                    temperature: true
                                                    tone: root.status.gpu_temp >= 80 ? systemTheme.error : systemTheme.tertiary
                                                    visible: root.gpuAvailable
                                                }
                                            }
                                        }
                                    }

                                    BentoTile {
                                        Layout.preferredWidth: 252
                                        Layout.columnSpan: root.disks.length || graphGrid.columns === 1 ? 1 : 2

                                        contentItem: RowLayout {
                                            spacing: 8

                                            MetricGraph {
                                                label: "↓ Down"
                                                metric: "download"
                                                unit: ""
                                                rate: true
                                                tone: systemTheme.accent
                                            }

                                            MetricGraph {
                                                label: "↑ Up"
                                                metric: "upload"
                                                unit: ""
                                                rate: true
                                                tone: systemTheme.secondary
                                            }
                                        }
                                    }

                                    BentoTile {
                                        Layout.preferredWidth: 180
                                        visible: root.disks.length > 0

                                        contentItem: MetricGraph {
                                            label: "Disk I/O"
                                            metric: "disk"
                                            unit: ""
                                            rate: true
                                            tone: systemTheme.secondary
                                        }
                                    }
                                }

                                GridLayout {
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 10
                                    Layout.rightMargin: 10
                                    Layout.bottomMargin: 7
                                    visible: root.disks.length > 0
                                    columns: graphGrid.columns
                                    columnSpacing: graphGrid.columnSpacing
                                    rowSpacing: 5

                                    Repeater {
                                        model: root.disks

                                        ColumnLayout {
                                            id: drive
                                            required property var modelData
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            Layout.preferredWidth: 1
                                            spacing: 3
                                            readonly property color tone: modelData.usage_pct >= 90 ? systemTheme.error : systemTheme.accent

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 6

                                                Text {
                                                    Layout.fillWidth: true
                                                    text: drive.modelData.name
                                                    textFormat: Text.PlainText
                                                    elide: Text.ElideRight
                                                    color: systemTheme.accent
                                                    font.family: root.fontFamily
                                                    font.pixelSize: 9
                                                }

                                                Text {
                                                    text: drive.modelData.free_gb.toFixed(0) + " GiB free"
                                                    color: systemTheme.secondary
                                                    font.family: root.fontFamily
                                                    font.pixelSize: 9
                                                }
                                            }

                                            Rectangle {
                                                Layout.fillWidth: true
                                                height: 2
                                                color: Qt.alpha(drive.tone, 0.20)

                                                Rectangle {
                                                    width: parent.width * (root.percent(drive.modelData.usage_pct) ?? 0) / 100
                                                    height: parent.height
                                                    color: drive.tone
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
    }
}
