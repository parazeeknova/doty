import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import "connectivity" as Panel

Panel.Popup {
    id: root

    ipcTarget: "network_popup"
    holdWhileClosing: action.running
    readonly property string helper: Qt.resolvedUrl("get_network_status").toString().replace(/^file:\/\//, "")
    property var status: null
    property string selectedSsid: ""
    property string passwordSsid: ""
    property string passphrase: ""
    property string confirmForget: ""
    property bool moreOpen: Quickshell.env("QS_VPN_SETTINGS") === "1"
    property bool dnsOpen: false
    property string customDnsUuid: ""
    property string error: ""
    property string workingLabel: ""
    property bool scanning: false
    property bool resetRequested: false
    property bool showWarpTerms: false
    property string launchPage: Quickshell.env("QS_NETWORK_PAGE")
    onPageRequested: page => {
        root.launchPage = page;
        if (root.status && (page !== "dns" || root.dnsProfile)) {
            root.openPage(page);
            root.launchPage = "";
        }
    }

    function openPage(page: string): void {
        if (page === "wifi" || page === "dns" || page === "radios") {
            moreOpen = page === "radios";
            dnsOpen = page === "dns";
        }
    }

    readonly property bool busy: action.running || scanning
    readonly property bool wifi: status?.wifi_enabled ?? false
    readonly property bool connected: status?.connected ?? false
    readonly property string iface: status?.wifi_device ?? ""
    readonly property var dnsProfile: status?.dns_profile ?? null
    readonly property string warpState: status?.warp_state ?? "unavailable"
    readonly property string tailscaleState: status?.tailscale_state ?? ""
    readonly property bool warpActive: warpState === "connected" || warpState === "connecting"

    function switchVpn(target) {
        showWarpTerms = false;
        const label = target === "register-warp" ? "Registering WARP…" : target === "warp" ? "Switching to WARP…" : "Switching to Tailscale…";
        run(label, [helper, "--vpn", target]);
    }

    function signalIcon(strength) {
        return strength >= 75 ? "󰤨" : strength >= 50 ? "󰤥" : strength >= 25 ? "󰤢" : "󰤟";
    }

    function band(frequency) {
        return frequency >= 5925 ? "6 GHz" : frequency >= 4900 ? "5 GHz" : frequency > 0 ? "2.4 GHz" : "";
    }

    function secure(net) {
        return !!net.security && net.security !== "--" && !/^OWE(?:-TM)?$/i.test(net.security);
    }

    function refresh(scan) {
        if (reader.running || action.running)
            return;
        scanning = scan;
        reader.command = scan ? [helper, "--rescan"] : [helper];
        reader.running = true;
    }

    function useSnapshot(data) {
        if (dnsProfile?.uuid !== data.dns_profile?.uuid)
            dnsOpen = false;
        status = data;
        if (launchPage && (launchPage !== "dns" || dnsProfile)) {
            openPage(launchPage);
            launchPage = "";
        }
        if (customDnsUuid !== (dnsProfile?.uuid ?? ""))
            customDnsUuid = "";
        syncNetworks(wifiNetworks, data.networks);
    }

    function syncNetworks(model, networks) {
        for (let index = 0; index < networks.length; index++) {
            const network = networks[index];
            const snapshot = JSON.stringify(network);
            let previous = index;
            while (previous < model.count && model.get(previous).ssidKey !== network.ssid)
                previous++;
            if (previous === model.count) {
                model.insert(index, {
                    ssidKey: network.ssid,
                    snapshot: snapshot
                });
            } else {
                if (previous !== index)
                    model.move(previous, index, 1);
                if (model.get(index).snapshot !== snapshot)
                    model.setProperty(index, "snapshot", snapshot);
            }
        }
        if (model.count > networks.length)
            model.remove(networks.length, model.count - networks.length);
    }

    ListModel {
        id: wifiNetworks
    }

    function run(label, command, secret = "") {
        if (busy)
            return;
        error = "";
        workingLabel = label;
        passphrase = secret;
        action.command = command;
        action.running = true;
    }

    function toggleNetwork(net) {
        confirmForget = "";
        error = "";
        selectedSsid = selectedSsid === net.ssid ? "" : net.ssid;
        if (passwordSsid !== selectedSsid)
            passwordSsid = "";
    }

    function activateNetwork(net) {
        if (net.active) {
            run("Disconnecting…", ["nmcli", "--wait", "15", "device", "disconnect", iface]);
        } else if (net.uuid) {
            const args = ["nmcli", "--wait", "28", "connection", "up", "uuid", net.uuid, "ifname", iface];
            if (net.bssid)
                args.push("ap", net.bssid);
            run("Connecting…", args);
        } else if (!secure(net)) {
            run("Connecting…", ["nmcli", "--wait", "28", "device", "wifi", "connect", net.bssid || net.ssid, "ifname", iface]);
        } else if (/(802\.1X|EAP|WEP)/i.test(net.security)) {
            Quickshell.execDetached(["nm-connection-editor"]);
            closeRequested();
        } else {
            selectedSsid = net.ssid;
            passwordSsid = net.ssid;
            error = "";
        }
    }

    function join(net, password) {
        const sae = /WPA3|SAE/i.test(net.security) && !/WPA1|WPA2/.test(net.security);
        run("Connecting…", [helper, "--join-psk", net.ssid, iface, net.bssid, sae ? "sae" : "wpa-psk"], password);
    }

    function setDns(provider, servers = "") {
        if (dnsProfile)
            run("Applying DNS…", [helper, "--dns", iface, dnsProfile.uuid, provider, servers]);
    }

    Component.onCompleted: {
        if (launchPage !== "dns") {
            openPage(launchPage);
            launchPage = "";
        }
        refresh(false);
    }

    Timer {
        interval: 5000
        repeat: true
        running: true
        onTriggered: root.refresh(false)
    }

    Process {
        id: reader
        environment: ({
                "LC_ALL": "C"
            })

        stdout: StdioCollector {
            id: snapshot
            onStreamFinished: {
                try {
                    root.useSnapshot(JSON.parse(text));
                } catch (_) {
                    if (!root.status)
                        root.error = "NetworkManager status is unavailable.";
                }
            }
        }

        onExited: (code, status) => {
            if (code !== 0 || status !== 0)
                root.error = root.scanning ? "Wi-Fi scan failed." : "NetworkManager status is unavailable.";
            root.scanning = false;
        }
    }

    Process {
        id: action
        stdinEnabled: true
        environment: ({
                "LC_ALL": "C"
            })
        stderr: StdioCollector {
            id: actionError
        }
        stdout: StdioCollector {
            onStreamFinished: {
                if (action.command[0] !== root.helper || action.command[1] !== "--vpn" || !text.trim())
                    return;
                try {
                    const url = JSON.parse(text).auth_url;
                    if (typeof url === "string" && /^https:\/\/\S+$/.test(url))
                        Qt.openUrlExternally(url);
                } catch (_) {}
            }
        }

        onStarted: {
            if (root.passphrase !== "")
                write(root.passphrase + "\n");
            root.passphrase = "";
        }

        onExited: (code, status) => {
            root.passphrase = "";
            if (code !== 0 || status !== 0) {
                root.error = actionError.text.trim().replace(/^Error:\s*/i, "") || "Could not complete the action.";
            } else {
                root.passwordSsid = "";
                root.confirmForget = "";
                root.customDnsUuid = "";
            }
            root.workingLabel = "";
            refreshAfterAction.restart();
        }
    }

    Timer {
        id: refreshAfterAction
        interval: 220
        onTriggered: root.refresh(false)
    }

    component EntryField: TextField {
        id: field
        Layout.fillWidth: true
        implicitHeight: 18
        enabled: !root.busy
        placeholderTextColor: Panel.Colors.muted
        color: Panel.Colors.accent
        selectionColor: Panel.Colors.highlight
        selectedTextColor: Panel.Colors.accent
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 8

        background: Rectangle {
            color: Panel.Colors.line
            border.color: field.activeFocus ? Panel.Colors.accent : Panel.Colors.line
        }
    }

    component Metric: RowLayout {
        property string label
        property string value
        Layout.fillWidth: true
        spacing: 7

        Panel.Caption {
            text: parent.label
            color: Panel.Colors.muted
        }

        Panel.Caption {
            Layout.fillWidth: true
            text: parent.value || "—"
            horizontalAlignment: Text.AlignRight
            elide: Text.ElideMiddle
        }
    }

    component WifiRow: ColumnLayout {
        id: row

        required property var network
        readonly property bool expanded: root.selectedSsid === network.ssid
        readonly property bool needsEditor: !network.uuid && /(802\.1X|EAP|WEP)/i.test(network.security)

        Layout.fillWidth: true
        spacing: 3

        Panel.Control {
            Layout.fillWidth: true
            row: true
            selected: row.expanded
            text: (row.network.active ? "󰄬" : root.signalIcon(row.network.signal)) + "  " + row.network.ssid
            detail: row.network.available ? (root.secure(row.network) ? "󰌾 " : "") + row.network.signal + "%" : "Out of range"
            onClicked: root.toggleNetwork(row.network)
        }

        RowLayout {
            Layout.fillWidth: true
            visible: row.expanded && root.passwordSsid !== row.network.ssid
            spacing: 3

            Panel.Control {
                Layout.fillWidth: true
                text: row.network.active ? "Disconnect" : row.needsEditor ? "Settings" : "Connect"
                enabled: !root.busy && root.iface !== "" && (row.network.available === true || row.network.active === true)
                onClicked: root.activateNetwork(row.network)
            }

            Panel.Control {
                visible: !!row.network.uuid
                text: "Auto " + (row.network.autoconnect ? "on" : "off")
                selected: row.network.autoconnect === true
                enabled: !root.busy
                onClicked: root.run("Saving…", ["nmcli", "connection", "modify", "uuid", row.network.uuid, "connection.autoconnect", row.network.autoconnect ? "no" : "yes"])
            }

            Panel.Control {
                visible: !!row.network.uuid
                text: root.confirmForget === row.network.uuid ? "Confirm" : "Forget"
                enabled: !root.busy
                onClicked: {
                    if (root.confirmForget !== row.network.uuid) {
                        root.confirmForget = row.network.uuid;
                        return;
                    }
                    root.run("Forgetting…", ["nmcli", "connection", "delete", "uuid", row.network.uuid]);
                }
            }
        }

        ColumnLayout {
            visible: row.expanded && row.network.active === true
            Layout.fillWidth: true
            spacing: 2

            Metric {
                label: "Link"
                value: [root.band(row.network.frequency), root.status?.active_speed].filter(Boolean).join(" · ")
            }
            Metric {
                label: "IP"
                value: root.status?.details?.ip_address ?? ""
            }
            Metric {
                label: "Gateway"
                value: root.status?.details?.gateway ?? ""
            }
            Metric {
                label: "DNS"
                value: root.status?.details?.dns ?? ""
            }
            Metric {
                label: "Subnet"
                value: root.status?.details?.subnet ?? ""
            }
            Metric {
                label: "Security"
                value: root.status?.details?.security ?? ""
            }
            Metric {
                label: "BSSID"
                value: root.status?.details?.bssid ?? ""
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: row.expanded && root.passwordSsid === row.network.ssid
            spacing: 3

            EntryField {
                id: password
                echoMode: TextInput.Password
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                placeholderText: "Wi-Fi password"
                Accessible.name: "Wi-Fi password"

                onVisibleChanged: {
                    if (visible)
                        forceActiveFocus(Qt.TabFocusReason);
                    else
                        clear();
                }
                onAccepted: joinBtn.clicked()
            }

            Panel.Control {
                id: joinBtn
                text: "Join"
                enabled: !root.busy && password.text.length > 0
                onClicked: {
                    if (!enabled)
                        return;
                    root.join(row.network, password.text);
                    password.clear();
                }
            }

            Panel.Control {
                text: "Cancel"
                enabled: !root.busy
                onClicked: {
                    root.passwordSsid = "";
                    root.error = "";
                }
            }
        }

        Panel.Caption {
            Layout.fillWidth: true
            visible: row.expanded && root.passwordSsid === row.network.ssid && text !== ""
            text: root.workingLabel || root.error
            wrapMode: Text.Wrap
            font.bold: true
        }
    }

    panelContent: Component {
        ColumnLayout {
            spacing: 5

            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Panel.Caption {
                    text: root.wifi ? root.signalIcon(root.status?.active_signal ?? 0) : "󰤭"
                    font.pixelSize: 12
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 1

                    Panel.Caption {
                        text: "Wi-Fi"
                        font.pixelSize: 9
                        font.bold: true
                    }

                    Panel.Caption {
                        Layout.fillWidth: true
                        text: !root.status ? "Reading NetworkManager…" : root.connected ? (root.status.active_ssid || "Connected") : root.wifi ? "Disconnected" : "Turned off"
                        color: Panel.Colors.muted
                        elide: Text.ElideRight
                    }
                }

                Panel.Control {
                    text: root.wifi ? "On" : "Off"
                    Accessible.name: root.wifi ? "Turn Wi-Fi off" : "Turn Wi-Fi on"
                    selected: root.wifi
                    enabled: root.status != null && !root.busy
                    onClicked: root.run("Changing Wi-Fi…", ["nmcli", "radio", "wifi", root.wifi ? "off" : "on"])
                }
            }

            Panel.Control {
                Layout.fillWidth: true
                visible: root.dnsProfile !== null
                row: true
                text: "DNS"
                detail: root.dnsProfile?.provider ?? ""
                trailingMark: root.dnsOpen ? "▴" : "▾"
                selected: root.dnsOpen
                enabled: !root.busy
                Accessible.name: "DNS provider: " + detail + (root.dnsOpen ? ", expanded" : ", collapsed")
                onClicked: root.dnsOpen = !root.dnsOpen
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 8
                visible: root.dnsProfile !== null && root.dnsOpen
                spacing: 1
                Repeater {
                    model: ["DHCP", "Cloudflare", "Google", "Custom"]
                    Panel.Control {
                        required property string modelData
                        Layout.fillWidth: true
                        row: true
                        text: modelData
                        selected: root.dnsProfile?.provider === modelData
                        enabled: !root.busy
                        onClicked: {
                            root.dnsOpen = false;
                            if (modelData === "Custom") {
                                dnsServers.text = root.dnsProfile.provider === "Custom" ? root.dnsProfile.servers : "";
                                root.error = "";
                                root.customDnsUuid = root.dnsProfile.uuid;
                                dnsServers.forceActiveFocus(Qt.TabFocusReason);
                            } else {
                                root.customDnsUuid = "";
                                root.setDns(modelData);
                            }
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                visible: root.customDnsUuid !== ""
                spacing: 3

                EntryField {
                    id: dnsServers
                    placeholderText: "IPv4 or IPv6 addresses"
                    Accessible.name: "Custom DNS servers"
                    onAccepted: applyDnsButton.clicked()
                }

                Panel.Control {
                    id: applyDnsButton
                    text: "Apply"
                    enabled: !root.busy && dnsServers.text.trim() !== ""
                    onClicked: {
                        if (enabled)
                            root.setDns("Custom", dnsServers.text);
                    }
                }

                Panel.Control {
                    text: "Cancel"
                    enabled: !root.busy
                    onClicked: {
                        root.customDnsUuid = "";
                        root.error = "";
                    }
                }
            }

            Panel.Section {
                title: "Wi-Fi networks"
                visible: root.wifi

                headerAction: Panel.Control {
                    row: true
                    text: root.scanning ? "Scanning…" : "󰑐 Refresh"
                    enabled: !root.busy && !reader.running
                    onClicked: root.refresh(true)
                }

                Repeater {
                    model: wifiNetworks
                    delegate: WifiRow {
                        required property string snapshot
                        network: JSON.parse(snapshot)
                    }
                }

                Panel.Caption {
                    visible: !root.scanning && wifiNetworks.count === 0
                    text: "No networks found"
                    color: Panel.Colors.muted
                }
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 1
                color: Panel.Colors.line
            }

            Panel.Control {
                Layout.fillWidth: true
                row: true
                text: "More"
                trailingMark: root.moreOpen ? "−" : "+"
                onClicked: {
                    root.moreOpen = !root.moreOpen;
                    root.resetRequested = false;
                }
            }

            ColumnLayout {
                visible: root.moreOpen
                Layout.fillWidth: true
                spacing: 4

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    text: "Airplane mode"
                    detail: root.status?.airplane_mode ? "On" : "Off"
                    selected: root.status?.airplane_mode ?? false
                    enabled: root.status != null && !root.busy
                    onClicked: root.run("Changing airplane mode…", ["rfkill", root.status.airplane_mode ? "unblock" : "block", "all"])
                }

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    text: "WARP"
                    detail: ({
                            unregistered: "Set up",
                            connected: "On",
                            connecting: "Connecting…",
                            disconnecting: "Disconnecting…",
                            unable: "Connection failed",
                            unavailable: "Unavailable"
                        })[root.warpState] ?? "Off"
                    selected: root.warpActive
                    enabled: !root.busy && root.warpState !== "unavailable"
                    onClicked: {
                        if (root.warpState === "unregistered")
                            root.showWarpTerms = !root.showWarpTerms;
                        else
                            root.switchVpn(root.warpActive ? "tailscale" : "warp");
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    visible: root.showWarpTerms && root.warpState === "unregistered"
                    spacing: 3

                    Panel.Control {
                        Layout.fillWidth: true
                        text: "WARP terms ↗"
                        onClicked: Qt.openUrlExternally("https://developers.cloudflare.com/warp-client/legal/")
                    }

                    Panel.Control {
                        Layout.fillWidth: true
                        text: "Accept & connect"
                        enabled: !root.busy
                        onClicked: root.switchVpn("register-warp")
                    }
                }

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    text: "Tailscale"
                    detail: ({
                            Running: root.status?.tailscale_ip || "On",
                            Starting: "Connecting…",
                            NeedsLogin: "Sign in",
                            NeedsMachineAuth: "Approval required",
                            "": "Unavailable"
                        })[root.tailscaleState] ?? "Off"
                    selected: root.tailscaleState === "Running"
                    enabled: !root.busy && root.tailscaleState !== "" && (root.tailscaleState !== "Running" || root.warpActive)
                    onClicked: root.switchVpn("tailscale")
                }

                Repeater {
                    model: root.status?.vpns ?? []
                    Panel.Control {
                        required property var modelData
                        Layout.fillWidth: true
                        row: true
                        text: modelData.name
                        detail: modelData.active ? "Disconnect" : "Connect"
                        enabled: !root.busy
                        onClicked: root.run("Changing VPN…", ["nmcli", "--wait", "25", "connection", modelData.active ? "down" : "up", "uuid", modelData.uuid])
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 3

                    Panel.Control {
                        Layout.fillWidth: true
                        text: "Settings"
                        Accessible.name: "Network settings"
                        onClicked: {
                            Quickshell.execDetached(["nm-connection-editor"]);
                            root.closeRequested();
                        }
                    }

                    Panel.Control {
                        Layout.fillWidth: true
                        text: "Restart Wi-Fi"
                        enabled: root.wifi && !root.busy
                        onClicked: root.run("Restarting Wi-Fi…", ["sh", "-c", "nmcli radio wifi off && sleep 0.5 && nmcli radio wifi on"])
                    }

                    Panel.Control {
                        Layout.fillWidth: true
                        text: "Flush DNS"
                        enabled: !root.busy
                        onClicked: root.run("Flushing DNS…", ["nmcli", "--wait", "10", "general", "reload", "dns-full"])
                    }

                    Panel.Control {
                        Layout.fillWidth: true
                        text: root.resetRequested ? "Confirm" : "Reset"
                        Accessible.name: root.resetRequested ? "Confirm network reset" : "Reset networking"
                        enabled: !root.busy
                        onClicked: {
                            if (!root.resetRequested) {
                                root.resetRequested = true;
                                return;
                            }
                            root.resetRequested = false;
                            root.run("Resetting networking…", ["sh", "-c", "nmcli networking off && sleep 0.5 && nmcli networking on"]);
                        }
                    }
                }
            }

            Panel.Caption {
                Layout.fillWidth: true
                visible: root.passwordSsid === "" && text !== ""
                text: root.workingLabel || root.error
                wrapMode: Text.Wrap
                font.bold: true
            }
        }
    }
}
