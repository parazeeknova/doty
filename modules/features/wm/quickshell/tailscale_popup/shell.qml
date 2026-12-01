import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import "connectivity" as Panel

Panel.Popup {
    id: root

    ipcTarget: "tailscale_popup"
    readonly property bool warpActive: Quickshell.env("QS_WARP_ACTIVE") === "1"
    property var status: null
    property var devices: []
    property string deviceSignature: ""
    property string selectedDevice: ""
    property string error: ""
    property string copied: ""

    readonly property string backendState: status?.BackendState ?? ""
    readonly property bool connected: backendState === "Running"
    readonly property int onlineCount: devices.filter(device => device.online).length
    readonly property string connectionLabel: {
        if (!status)
            return error ? "Unavailable" : "Reading status…";
        if (warpActive && !connected)
            return "Paused for WARP";
        return ({
            Running: "Connected",
            Starting: "Connecting…",
            Stopped: "Disconnected",
            NeedsLogin: "Sign in required",
            NeedsMachineAuth: "Device approval required",
            NoState: "Disconnected"
        })[backendState] ?? "Unavailable";
    }

    function summarizeDevice(node, key) {
        return {
            key: key,
            title: node.HostName || node.DNSName?.split(".")[0] || "Unnamed device",
            dns: node.DNSName?.replace(/\.$/, "") ?? "",
            ips: node.TailscaleIPs ?? [],
            online: node.Online === true,
            os: node.OS ?? "",
            lastSeen: node.LastSeen ?? "",
            exitNode: node.ExitNode === true,
            exitNodeOption: node.ExitNodeOption === true
        };
    }

    function updateStatus(text) {
        try {
            const next = JSON.parse(text);
            if (typeof next?.BackendState !== "string")
                throw new Error("Missing backend state");
            const peers = Object.entries(next.Peer ?? {})
                .map(([key, node]) => summarizeDevice(node, key))
                .sort((a, b) => Number(b.online) - Number(a.online) || a.title.localeCompare(b.title));
            const signature = JSON.stringify(peers);
            if (signature !== deviceSignature) {
                devices = peers;
                deviceSignature = signature;
                if (!peers.some(peer => peer.key === selectedDevice))
                    selectedDevice = "";
            }
            status = next;
            error = "";
        } catch (_) {
            error = status ? "Refresh failed. Showing last known status." : "Could not read Tailscale status.";
        }
    }

    function copyAddress(address) {
        Quickshell.execDetached(["wl-copy", address]);
        copied = address;
        copiedTimer.restart();
    }

    function openVpnSettings() {
        closeRequested();
        Quickshell.execDetached(["env", "QS_VPN_SETTINGS=1", "quickshell", "--no-duplicate", "--config", "network_popup"]);
    }

    function lastSeen(timestamp) {
        if (!timestamp || timestamp.startsWith("0001-"))
            return "";
        const date = new Date(timestamp);
        return Number.isNaN(date.getTime()) ? "" : Qt.formatDateTime(date, "dd MMM, HH:mm");
    }

    Timer {
        interval: 5000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: statusReader.running = true
    }

    Timer {
        id: copiedTimer
        interval: 1300
        onTriggered: root.copied = ""
    }

    Process {
        id: statusReader
        command: ["timeout", "4s", "tailscale", "status", "--json"]

        stdout: StdioCollector {
            onStreamFinished: root.updateStatus(text)
        }
    }

    component Metric: RowLayout {
        id: metric

        required property string label
        required property string value
        Layout.fillWidth: true
        visible: value !== ""
        spacing: 5

        Panel.Caption {
            color: Panel.Colors.muted
            text: metric.label
        }

        Panel.Caption {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideMiddle
            text: metric.value
        }
    }

    component AddressList: ColumnLayout {
        id: addressList

        required property var addresses
        Layout.fillWidth: true
        spacing: 1

        Repeater {
            model: addressList.addresses

            Panel.Control {
                required property string modelData
                Layout.fillWidth: true
                row: true
                text: modelData
                detail: root.copied === modelData ? "Copied" : "Copy"
                Accessible.name: "Copy Tailscale IP " + modelData
                onClicked: root.copyAddress(modelData)
            }
        }
    }

    component DeviceRow: ColumnLayout {
        id: deviceRow

        required property var peer
        readonly property bool expanded: root.selectedDevice === peer.key
        Layout.fillWidth: true
        spacing: 2

        RowLayout {
            Layout.fillWidth: true
            spacing: 3

            Rectangle {
                Layout.preferredWidth: 6
                Layout.preferredHeight: 6
                color: deviceRow.peer.online ? Panel.Colors.accent : "transparent"
                border.color: deviceRow.peer.online ? Panel.Colors.accent : Panel.Colors.muted
            }

            Panel.Control {
                Layout.fillWidth: true
                row: true
                selected: deviceRow.expanded
                text: deviceRow.peer.title
                detail: deviceRow.peer.online ? "Online" : "Offline"
                trailingMark: deviceRow.expanded ? "−" : "+"
                onClicked: root.selectedDevice = deviceRow.expanded ? "" : deviceRow.peer.key
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 9
            visible: deviceRow.expanded
            spacing: 1

            Metric {
                label: "OS"
                value: deviceRow.peer.os
            }

            Metric {
                label: "DNS"
                value: deviceRow.peer.dns
            }

            Metric {
                label: "Last seen"
                value: deviceRow.peer.online ? "" : root.lastSeen(deviceRow.peer.lastSeen)
            }

            Metric {
                label: "Exit node"
                value: deviceRow.peer.exitNode ? "In use" : deviceRow.peer.exitNodeOption ? "Available" : ""
            }

            AddressList {
                addresses: deviceRow.peer.ips
            }
        }
    }

    panelContent: Component {
        ColumnLayout {
            spacing: 5

            Item {
                Layout.fillWidth: true
                implicitHeight: Math.max(titleRow.implicitHeight, refreshButton.implicitHeight)

                RowLayout {
                    id: titleRow
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 5

                    Item {
                        implicitWidth: headerLogo.width
                        implicitHeight: headerLogo.height

                        VpnIcon {
                            id: headerLogo
                            anchors.centerIn: parent
                            warp: false
                            connected: true
                            accent: Panel.Colors.accent
                        }
                    }

                    ColumnLayout {
                        spacing: 1

                        Panel.Caption {
                            text: "Tailscale"
                            font.pixelSize: 9
                            font.bold: true
                        }

                        Panel.Caption {
                            text: root.connectionLabel
                            color: Panel.Colors.muted
                        }
                    }
                }

                Panel.Control {
                    id: refreshButton
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 22
                    text: "󰑐"
                    Accessible.name: "Refresh Tailscale status"
                    enabled: !statusReader.running
                    onClicked: statusReader.running = true
                }
            }

            Panel.Caption {
                Layout.fillWidth: true
                text: root.error
                visible: text !== ""
                wrapMode: Text.Wrap
            }

            Panel.Section {
                title: "This device"
                visible: root.status !== null && (root.status.Self?.TailscaleIPs?.length ?? 0) > 0

                Metric {
                    label: "Name"
                    value: root.status?.Self?.HostName ?? ""
                }

                Metric {
                    label: "Tailnet"
                    value: root.status?.CurrentTailnet?.Name ?? ""
                }

                Metric {
                    label: "MagicDNS"
                    value: root.status?.CurrentTailnet ? (root.status.CurrentTailnet.MagicDNSEnabled ? "On" : "Off") : ""
                }

                AddressList {
                    addresses: root.status?.Self?.TailscaleIPs ?? []
                }
            }

            Panel.Section {
                title: "Devices"
                visible: root.status !== null

                Panel.Caption {
                    color: Panel.Colors.muted
                    text: {
                        if (root.devices.length > 0)
                            return root.onlineCount + " online · " + (root.devices.length - root.onlineCount) + " offline";
                        return root.connected ? "No other devices" : "Connect to see other devices";
                    }
                }

                Repeater {
                    model: root.devices

                    DeviceRow {
                        required property var modelData
                        peer: modelData
                    }
                }
            }

            Panel.Control {
                Layout.fillWidth: true
                text: "VPN settings"
                onClicked: root.openVpnSettings()
            }
        }
    }
}
