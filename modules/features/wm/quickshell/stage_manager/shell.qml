pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

Scope {
    id: root

    signal toggleOn(string output)
    signal hideAll

    Theme {
        id: stageTheme
    }

    Timer {
        id: trayRefresh
        interval: 95
        onTriggered: Hyprland.refreshToplevels()
    }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "dotywebappvisibility")
                trayRefresh.restart();
        }
    }

    IpcHandler {
        target: "stage_manager"

        function toggle(): void {
            const output = Hyprland.focusedMonitor?.name || Quickshell.screens[0]?.name || "";
            root.toggleOn(output);
        }

        function close(): void {
            root.hideAll();
        }
    }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: panel
            required property var modelData
            screen: modelData

            readonly property var monitor: Hyprland.monitorFor(modelData)
            readonly property int currentWorkspace: monitor?.activeWorkspace?.id ?? -1
            readonly property var workspaces: Hyprland.workspaces.values.filter(ws => ws.id > 0 && ws.monitor?.name === panel.modelData.name)
            readonly property var windows: {
                const workspaceIds = new Set(workspaces.map(ws => ws.id));
                return Hyprland.toplevels.values.filter(window => workspaceIds.has(window.workspace?.id) && window.lastIpcObject?.address && window.lastIpcObject.hidden !== true).sort((a, b) => a.workspace.id - b.workspace.id || (a.lastIpcObject.focusHistoryID ?? 999) - (b.lastIpcObject.focusHistoryID ?? 999));
            }
            readonly property var emptyWorkspaces: {
                const occupied = new Set(windows.map(window => window.workspace.id));
                return workspaces.filter(ws => ws.id !== currentWorkspace && !occupied.has(ws.id)).sort((a, b) => a.id - b.id);
            }
            property bool revealed: false
            readonly property bool available: windows.length > 0 || emptyWorkspaces.length > 0
            readonly property int verticalInset: stageTheme.floatingMode ? 28 : 10
            readonly property int planeWidth: Math.min(294, width - 46)
            readonly property int slotHeight: Math.round(planeWidth * 0.60) + 18
            readonly property int chipHeight: 25
            readonly property int chipsSpace: emptyWorkspaces.length ? chipHeight + 12 : 0
            readonly property int visibleRows: Math.max(1, Math.min(4, Math.floor((height - 2 * verticalInset - chipsSpace - 16) / slotHeight)))

            anchors {
                top: true
                right: true
                bottom: true
            }
            implicitWidth: Math.max(160, Math.min(344, modelData.width * 0.28))
            color: "transparent"
            focusable: false
            exclusionMode: PanelWindow.ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "doty-stage-manager"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            function showStages() {
                Hyprland.refreshToplevels();
                if (!available)
                    return;
                foldDelay.stop();
                revealed = true;
            }

            function fold() {
                foldDelay.stop();
                revealed = false;
            }

            function focusWorkspace(id) {
                fold();
                if (id !== currentWorkspace)
                    Hyprland.dispatch("hl.dsp.focus({ workspace = " + id + " })");
            }

            function focusWindow(window) {
                const address = window.lastIpcObject?.address;
                if (!address)
                    return;
                fold();
                Hyprland.dispatch("hl.dsp.focus({ window = " + JSON.stringify("address:" + address) + " })");
            }

            onAvailableChanged: if (!available)
                fold()
            onCurrentWorkspaceChanged: fold()

            Connections {
                target: root
                function onToggleOn(output) {
                    if (output === panel.modelData.name && !panel.revealed)
                        panel.showStages();
                    else
                        panel.fold();
                }
                function onHideAll() {
                    panel.fold();
                }
            }

            IpcHandler {
                target: "stage-" + panel.modelData.name
                function status(): string {
                    return JSON.stringify({
                        revealed: panel.revealed,
                        current: panel.currentWorkspace,
                        visibleRows: panel.visibleRows,
                        scrollable: list.interactive,
                        windows: panel.windows.map((window, index) => ({
                                    address: window.lastIpcObject.address,
                                    workspace: window.workspace.id,
                                    preview: list.itemAtIndex(index)?.previewReady ?? false
                                })),
                        emptyWorkspaces: panel.emptyWorkspaces.map(ws => ws.id)
                    });
                }
            }

            Timer {
                id: foldDelay
                interval: 280
                onTriggered: panel.fold()
            }
            Timer {
                id: refreshDelay
                interval: 95
                onTriggered: Hyprland.refreshToplevels()
            }
            Connections {
                target: Hyprland
                enabled: panel.revealed
                function onRawEvent(event) {
                    if (/window|workspace|fullscreen|floating/.test(event.name))
                        refreshDelay.restart();
                }
            }

            mask: Region {
                x: Math.floor(rail.x)
                y: Math.floor(rail.y)
                width: panel.revealed ? Math.ceil(rail.width) : 0
                height: panel.revealed ? Math.ceil(rail.height) : 0
            }

            Rectangle {
                anchors.fill: parent
                opacity: panel.revealed ? 1 : 0
                Behavior on opacity {
                    NumberAnimation {
                        duration: 200
                    }
                }
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop {
                        position: 0
                        color: "transparent"
                    }
                    GradientStop {
                        position: 0.48
                        color: Qt.alpha(stageTheme.bg_dark, 0.12)
                    }
                    GradientStop {
                        position: 1
                        color: Qt.alpha(stageTheme.bg_dark, 0.48)
                    }
                }
            }

            Item {
                id: rail
                x: panel.revealed ? 0 : width
                y: Math.max(panel.verticalInset, (panel.height - height) / 2)
                width: panel.width
                height: Math.max(0, Math.min(Math.min(list.contentHeight, panel.visibleRows * panel.slotHeight) + panel.chipsSpace + 16, panel.height - 2 * panel.verticalInset))
                opacity: panel.revealed ? 1 : 0
                visible: opacity > 0

                Behavior on x {
                    NumberAnimation {
                        duration: 240
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on opacity {
                    NumberAnimation {
                        duration: 200
                    }
                }

                HoverHandler {
                    id: railPointer
                    enabled: panel.revealed
                    onHoveredChanged: {
                        if (hovered)
                            foldDelay.stop();
                        else if (panel.revealed)
                            foldDelay.restart();
                    }
                }

                ListView {
                    id: list
                    y: 8
                    width: parent.width - 6
                    height: Math.max(0, parent.height - panel.chipsSpace - 16)
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    interactive: contentHeight > height
                    model: ScriptModel {
                        values: panel.windows
                    }
                    ScrollBar.vertical: ScrollBar {
                        width: 3
                        policy: ScrollBar.AsNeeded
                    }

                    delegate: StageCard {
                        id: card
                        required property var modelData
                        width: list.width
                        height: panel.slotHeight
                        window: modelData
                        workspace: modelData.workspace?.id ?? -1
                        theme: stageTheme
                        planeWidth: panel.planeWidth
                        vanishingY: panel.height / 2 - rail.y - list.y - y + list.contentY
                        captureEnabled: panel.revealed && y < list.contentY + list.height && y + height > list.contentY
                        onChosen: panel.focusWindow(modelData)
                    }
                }

                Flickable {
                    anchors.right: parent.right
                    anchors.rightMargin: 18
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 8
                    width: Math.min(chips.implicitWidth, parent.width - 34)
                    height: panel.chipHeight
                    visible: panel.emptyWorkspaces.length > 0
                    contentWidth: chips.implicitWidth
                    contentHeight: height
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    Row {
                        id: chips
                        spacing: 5
                        Repeater {
                            model: panel.emptyWorkspaces
                            Rectangle {
                                id: chip
                                required property var modelData
                                width: Math.max(height, chipNumber.implicitWidth + 12)
                                height: panel.chipHeight
                                color: stageTheme.popupBgColor
                                border.color: Qt.alpha(stageTheme.accent, chipHit.containsMouse ? 0.65 : 0.22)

                                Text {
                                    id: chipNumber
                                    anchors.centerIn: parent
                                    text: chip.modelData.id
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 11
                                    color: chipHit.containsMouse ? stageTheme.accent : stageTheme.fg
                                }

                                MouseArea {
                                    id: chipHit
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: panel.focusWorkspace(chip.modelData.id)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
