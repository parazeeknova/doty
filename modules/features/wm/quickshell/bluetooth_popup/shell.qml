import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Bluetooth
import Quickshell.Services.UPower
import "connectivity" as Panel

Panel.Popup {
    id: root

    ipcTarget: "bluetooth_popup"
    readonly property var adapter: Bluetooth.defaultAdapter
    readonly property var devices: adapter?.devices?.values ?? []
    readonly property var connectedDevices: devices.filter(device => device.connected)
    readonly property var knownDevices: devices.filter(device => !device.connected && remembered(device))
    readonly property var nearbyDevices: devices.filter(device => !device.connected && !remembered(device) && humanName(device))
    property var scanningAdapter: null
    property bool scanned: false
    property var pendingDevice: null
    property string pendingAction: ""
    property string error: ""
    property string selectedAddress: ""
    property string confirmAddress: ""

    onCloseRequested: {
        if (pendingAction === "pair" && pendingDevice?.pairing)
            pendingDevice.cancelPair();
        stopScan();
    }
    Component.onDestruction: stopScan()

    function remembered(device): bool {
        return device.paired === true || device.bonded === true || device.trusted === true;
    }

    function humanName(device) {
        return device.name && !/^(?:(?:[\da-f]{2}[:-]){5}[\da-f]{2}|[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12})$/i.test(device.name);
    }

    function batteryText(device) {
        if (device.batteryAvailable)
            return Math.round(device.battery * 100) + "%";
        const address = device.address.replace(/:/g, "_").toLowerCase();
        const powerDevice = (UPower.devices?.values ?? []).find(source => source.nativePath?.toLowerCase().includes(address));
        return powerDevice ? Math.round(powerDevice.percentage * 100) + "%" : "";
    }

    function stopScan() {
        if (scanningAdapter)
            scanningAdapter.discovering = false;
        scanningAdapter = null;
        scanTimer.stop();
    }

    function scan() {
        error = "";
        scanned = true;
        scanningAdapter = adapter;
        adapter.discovering = true;
        scanTimer.restart();
    }

    function operate(device, operation) {
        if (pendingAction)
            return;
        error = "";
        confirmAddress = "";
        selectedAddress = device.address;
        pendingDevice = device;
        pendingAction = operation;
        actionTimer.restart();
        if (operation === "pair")
            device.pair();
        else if (operation === "connect")
            device.connect();
        else
            device.disconnect();
    }

    function updatePending() {
        const device = pendingDevice;
        if (!device)
            return;
        if (pendingAction === "pair" && (device.paired || device.bonded)) {
            device.trusted = true;
            pendingAction = "connect";
            if (!device.connected && device.state !== BluetoothDeviceState.Connecting)
                device.connect();
        }
        if ((pendingAction === "connect" && device.connected) || (pendingAction === "disconnect" && !device.connected)) {
            pendingAction = "";
            pendingDevice = null;
            actionTimer.stop();
        }
    }

    Connections {
        target: root.pendingDevice
        function onPairedChanged() {
            root.updatePending();
        }
        function onBondedChanged() {
            root.updatePending();
        }
        function onConnectedChanged() {
            root.updatePending();
        }
    }

    Timer {
        id: scanTimer
        interval: 20000
        onTriggered: root.stopScan()
    }

    Timer {
        id: actionTimer
        interval: 25000
        onTriggered: {
            if (root.pendingAction === "pair" && root.pendingDevice?.pairing)
                root.pendingDevice.cancelPair();
            root.error = root.pendingAction === "pair" ? "Pairing timed out. For PIN or passkey pairing, open Settings." : "Bluetooth did not finish that action.";
            root.pendingDevice = null;
            root.pendingAction = "";
        }
    }

    component DeviceList: Panel.Section {
        id: list

        property var entries: []

        Repeater {
            model: list.entries

            delegate: ColumnLayout {
                id: item

                required property var modelData
                readonly property string address: modelData.address
                readonly property bool expanded: root.selectedAddress === address
                readonly property bool pending: root.pendingDevice === modelData

                Layout.fillWidth: true
                spacing: 3

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    selected: item.expanded
                    text: {
                        const icon = item.modelData.icon ?? "";
                        const glyph = icon.includes("audio") ? "󰋋" : icon.includes("mouse") ? "󰍽" : icon.includes("keyboard") ? "󰌌" : icon.includes("gaming") ? "󰺵" : "󰂯";
                        return glyph + "  " + (item.modelData.name || item.address);
                    }
                    detail: item.pending ? "Working…" : root.batteryText(item.modelData)
                    trailingMark: item.expanded ? "−" : "+"
                    onClicked: {
                        root.confirmAddress = "";
                        root.selectedAddress = item.expanded ? "" : item.address;
                    }
                }

                RowLayout {
                    visible: item.expanded
                    Layout.fillWidth: true
                    spacing: 3

                    Panel.Control {
                        Layout.fillWidth: true
                        text: item.modelData.connected ? "Disconnect" : root.remembered(item.modelData) ? "Connect" : "Pair"
                        enabled: root.pendingAction === ""
                        onClicked: root.operate(item.modelData, item.modelData.connected ? "disconnect" : root.remembered(item.modelData) ? "connect" : "pair")
                    }

                    Panel.Control {
                        visible: root.remembered(item.modelData)
                        text: root.confirmAddress === item.address ? "Confirm forget" : "Forget"
                        enabled: root.pendingAction === ""
                        onClicked: {
                            if (root.confirmAddress !== item.address) {
                                root.confirmAddress = item.address;
                                return;
                            }
                            item.modelData.forget();
                            root.confirmAddress = "";
                            root.selectedAddress = "";
                        }
                    }
                }
            }
        }
    }

    panelContent: Component {
        ColumnLayout {
            spacing: 5

            Item {
                Layout.fillWidth: true
                implicitHeight: Math.max(headerText.implicitHeight, bluetoothSwitch.implicitHeight)

                RowLayout {
                    id: headerText
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 5

                    Panel.Caption {
                        text: !root.adapter?.enabled ? "󰂲" : root.connectedDevices.length ? "󰂱" : "󰂯"
                        font.pixelSize: 12
                    }

                    ColumnLayout {
                        spacing: 1
                        Panel.Caption {
                            text: "Bluetooth"
                            font.pixelSize: 9
                            font.bold: true
                        }
                        Panel.Caption {
                            text: !root.adapter ? "Adapter unavailable" : !root.adapter.enabled ? "Turned off" : root.connectedDevices.length ? root.connectedDevices.length + " connected" : "Ready to connect"
                            color: Panel.Colors.muted
                        }
                    }
                }

                Panel.Control {
                    id: bluetoothSwitch
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 28
                    text: root.adapter?.enabled ? "On" : "Off"
                    Accessible.name: root.adapter?.enabled ? "Turn Bluetooth off" : "Turn Bluetooth on"
                    selected: root.adapter?.enabled ?? false
                    enabled: root.adapter != null && root.pendingAction === ""
                    onClicked: {
                        root.error = "";
                        if (root.adapter.enabled)
                            root.stopScan();
                        root.adapter.enabled = !root.adapter.enabled;
                    }
                }
            }

            DeviceList {
                title: "Connected"
                entries: root.connectedDevices
                visible: root.adapter?.enabled === true && entries.length > 0
            }

            DeviceList {
                title: "Remembered devices"
                entries: root.knownDevices
                visible: root.adapter?.enabled === true && entries.length > 0
            }

            DeviceList {
                title: "Nearby devices"
                entries: root.scanned || root.adapter?.discovering ? root.nearbyDevices : []
                visible: root.adapter?.enabled ?? false

                headerAction: Panel.Control {
                    row: true
                    text: root.scanningAdapter ? "Stop scan" : root.adapter?.discovering ? "Scanning…" : "󰑐 Scan"
                    enabled: root.scanningAdapter != null || !root.adapter?.discovering
                    onClicked: root.scanningAdapter ? root.stopScan() : root.scan()
                }

                Panel.Caption {
                    visible: root.scanned && !root.adapter?.discovering && root.nearbyDevices.length === 0
                    Layout.fillWidth: true
                    color: Panel.Colors.muted
                    text: "No nearby devices found"
                }
            }

            Panel.Caption {
                visible: root.error !== ""
                Layout.fillWidth: true
                text: root.error
                wrapMode: Text.Wrap
                font.bold: true
            }

            Panel.Control {
                Layout.fillWidth: true
                text: "Bluetooth settings"
                onClicked: {
                    Quickshell.execDetached(["blueman-manager"]);
                    root.closeRequested();
                }
            }
        }
    }
}
