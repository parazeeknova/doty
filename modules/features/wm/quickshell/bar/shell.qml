//@ pragma UseQApplication
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Networking
import Quickshell.Services.Pipewire
import Quickshell.Services.SystemTray
import Quickshell.Services.UPower
import Quickshell.Wayland

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    property bool barEnabled: true
    property bool widgetsVisible: true
    property bool ipcHidden: false
    readonly property bool isVisible: root.barEnabled && root.widgetsVisible && !root.ipcHidden

    readonly property string barFont: "FiraCode Nerd Font"
    readonly property real barFontPointSize: 7.2

    // Active window title & per-workspace window counts (for empty/floating-only pill mode)
    property string activeWindowTitle: ""
    property var workspaceWindowCounts: ({})
    property var workspaceTiledCounts: ({})
    property bool wsCountsReady: false
    property bool wsCountsPending: false
    property bool barAnimEnabled: false
    property bool wallpaperSwitcherOpen: false
    property bool trayExpanded: false

    // Network status (polled via nmcli --rescan no + /proc/net/wireless dBm formula)
    property bool netWifiConnected: false
    property bool netWiredConnected: false
    property string netSsid: ""
    property int netSignal: 0

    // Tailscale status
    property bool tailscaleConnected: false
    property string tailscaleIp: ""
    property string tailscaleTooltip: "Tailscale: Disconnected"

    // Audio defaults (matching Waybar config)
    readonly property var ignoredSinks: ["Easy Effects Sink"]
    readonly property var defaultAudioIcons: ["", "󰕾"]
    readonly property var networkIcons: ["󰤯", "󰤟", "󰤢", "󰤥", "󰤨"]
    readonly property var batteryDefaultIcons: ["󰂎", "󰁺", "󰁻", "󰁼", "󰁽", "󰁾", "󰁿", "󰂀", "󰂁", "󰂂", "󰁹"]
    readonly property var batteryChargingIcons: ["󰢟", "󰢜", "󰂆", "󰂇", "󰂈", "󰢝", "󰂉", "󰢞", "󰂊", "󰂋", "󰂅"]

    Theme {
        id: theme
    }

    SystemClock {
        id: sysClock
        precision: SystemClock.Minutes
    }

    Component.onCompleted: {
        SystemTray.isService = false;
        activeWindowInitProc.running = true;
        wsCountsProc.running = true;
    }

    Timer {
        id: animEnableTimer
        interval: 60
        repeat: false
        onTriggered: root.barAnimEnabled = true
    }

    function requestWsCountsRefresh() {
        if (wsCountsProc.running) {
            root.wsCountsPending = true;
        } else {
            wsCountsProc.running = true;
        }
    }

    Process {
        id: wsCountsProc
        command: ["hyprctl", "clients", "-j"]
        running: false

        onRunningChanged: {
            if (!running && root.wsCountsPending) {
                root.wsCountsPending = false;
                running = true;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var list = JSON.parse(this.text);
                    var counts = {};
                    var tiled = {};
                    if (Array.isArray(list)) {
                        for (var i = 0; i < list.length; i++) {
                            var cl = list[i];
                            if (!cl || cl.mapped === false || cl.hidden === true)
                                continue;
                            var wsId = (cl.workspace && typeof cl.workspace.id === "number") ? cl.workspace.id : -1;
                            if (wsId <= 0)
                                continue;
                            counts[wsId] = (counts[wsId] || 0) + 1;
                            if (!cl.floating)
                                tiled[wsId] = (tiled[wsId] || 0) + 1;
                        }
                    }
                    root.workspaceWindowCounts = counts;
                    root.workspaceTiledCounts = tiled;
                    if (!root.wsCountsReady) {
                        root.wsCountsReady = true;
                        animEnableTimer.start();
                    }
                } catch (e) {}
            }
        }
    }

    // Seed active window title immediately at startup
    Process {
        id: activeWindowInitProc
        command: ["hyprctl", "activewindow", "-j"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    if (data && data.title !== undefined)
                        root.activeWindowTitle = String(data.title);
                } catch (e) {}
            }
        }
    }

    Connections {
        target: Hyprland

        function onActiveToplevelChanged() {
            if (Hyprland.activeToplevel && Hyprland.activeToplevel.title !== undefined) {
                root.activeWindowTitle = String(Hyprland.activeToplevel.title);
            } else {
                activeWindowInitProc.running = false;
                activeWindowInitProc.running = true;
            }
        }

        function onRawEvent(event) {
            if (event.name === "activewindow") {
                var parts = event.parse(2);
                if (parts && parts.length >= 2)
                    root.activeWindowTitle = String(parts[1]);
            } else if (event.name === "windowtitle" || event.name === "windowtitlev2" || event.name === "focusedmon" || event.name === "closewindow") {
                activeWindowInitProc.running = false;
                activeWindowInitProc.running = true;
            }

            if (event.name === "openwindow"
                    || event.name === "closewindow"
                    || event.name === "movewindow"
                    || event.name === "movewindowv2"
                    || event.name === "changefloatingmode"
                    || event.name === "workspace"
                    || event.name === "workspacev2"
                    || event.name === "createworkspace"
                    || event.name === "createworkspacev2"
                    || event.name === "destroyworkspace"
                    || event.name === "destroyworkspacev2"
                    || event.name === "focusedmon"
                    || event.name === "focusedmonv2") {
                root.requestWsCountsRefresh();
            }
        }
    }

    Connections {
        target: Hyprland.activeToplevel
        ignoreUnknownSignals: true

        function onTitleChanged() {
            if (Hyprland.activeToplevel)
                root.activeWindowTitle = String(Hyprland.activeToplevel.title || "");
        }
    }

    // State watchers for toggle_widgets / waybar_toggle parity
    FileView {
        id: barStateWatcher
        path: "file:///tmp/quickshell_waybar_state"
        watchChanges: true
        onLoaded: {
            var v = barStateWatcher.text().trim();
            if (v !== "")
                root.barEnabled = (v !== "false");
        }
        onFileChanged: reload()
    }

    FileView {
        id: barPersistentStateWatcher
        path: "file://" + root.homeDir + "/.cache/quickshell/waybar_state"
        watchChanges: true
        onLoaded: {
            var v = barPersistentStateWatcher.text().trim();
            if (v !== "")
                root.barEnabled = (v !== "false");
        }
        onFileChanged: reload()
    }

    FileView {
        id: widgetsStateWatcher
        path: "file:///tmp/quickshell_widgets_state"
        watchChanges: true
        onLoaded: {
            var v = widgetsStateWatcher.text().trim();
            if (v !== "")
                root.widgetsVisible = (v !== "false");
        }
        onFileChanged: reload()
    }

    IpcHandler {
        target: "bar"

        function onShow(): void {
            root.ipcHidden = false;
        }

        function onHide(): void {
            root.ipcHidden = true;
        }

        function onToggle(): void {
            root.ipcHidden = !root.ipcHidden;
        }

        function wallpaperOpen(): void {
            root.wallpaperSwitcherOpen = true;
        }

        function wallpaperClose(): void {
            root.wallpaperSwitcherOpen = false;
        }

        function trayClose(): void {
            root.trayExpanded = false;
        }
    }

    // Track active PipeWire sink so volume & mute properties stay reactive
    readonly property var activeAudioSink: {
        var def = Pipewire.defaultAudioSink;
        if (def && !root.isIgnoredSink(def))
            return def;
        var nodes = Pipewire.nodes.values;
        for (var i = 0; i < nodes.length; i++) {
            var n = nodes[i];
            if (n && n.isSink && !n.isStream && n.audio && !root.isIgnoredSink(n))
                return n;
        }
        return null;
    }

    PwObjectTracker {
        objects: root.activeAudioSink ? [root.activeAudioSink] : []
    }

    function isIgnoredSink(node) {
        if (!node)
            return true;
        for (var i = 0; i < root.ignoredSinks.length; i++) {
            if (node.description === root.ignoredSinks[i] || node.name === root.ignoredSinks[i])
                return true;
        }
        return false;
    }

    function audioText(): string {
        var sink = root.activeAudioSink;
        if (!sink || !sink.audio)
            return "";
        if (sink.audio.muted)
            return "";

        var vol = Math.round((sink.audio.volume || 0) * 100);
        var props = sink.properties || ({});
        var nameLower = String(sink.name || "").toLowerCase();
        var iconProp = String(props["device.icon-name"] || "").toLowerCase();
        var formFactor = String(props["device.form-factor"] || "").toLowerCase();
        var api = String(props["device.api"] || "").toLowerCase();

        var isBt = (nameLower.indexOf("bluez") !== -1) || (api.indexOf("bluez") !== -1) || (iconProp.indexOf("bluetooth") !== -1);

        var icon = "";
        if (formFactor === "headphone" || iconProp === "audio-headphones") {
            icon = "";
        } else if (formFactor === "hands-free" || iconProp === "audio-handsfree") {
            icon = "";
        } else if (formFactor === "headset" || iconProp === "audio-headset") {
            icon = "󰋎";
        } else if (formFactor === "phone" || formFactor === "portable") {
            icon = "";
        } else if (formFactor === "car") {
            icon = "";
        } else {
            icon = (vol < 50) ? root.defaultAudioIcons[0] : root.defaultAudioIcons[1];
        }

        if (isBt)
            return icon + "";
        return vol + " " + icon;
    }

    // Battery helper (matches format-full: "" and format-plugged: "")
    readonly property var batteryDevice: {
        var disp = UPower.displayDevice;
        if (disp && disp.isPresent && disp.type === UPowerDeviceType.Battery)
            return disp;
        var devs = UPower.devices.values;
        for (var i = 0; i < devs.length; i++) {
            var d = devs[i];
            if (d && d.isPresent && (d.isLaptopBattery || d.type === UPowerDeviceType.Battery))
                return d;
        }
        return null;
    }

    function batteryVisible(): bool {
        var bat = root.batteryDevice;
        if (!bat || !bat.isPresent)
            return false;
        if (bat.state === UPowerDeviceState.FullyCharged || bat.state === UPowerDeviceState.PendingCharge)
            return false;
        return true;
    }

    function batteryText(): string {
        var bat = root.batteryDevice;
        if (!bat || !bat.isPresent)
            return "";
        if (bat.state === UPowerDeviceState.FullyCharged || bat.state === UPowerDeviceState.PendingCharge)
            return "";

        var pctRaw = bat.percentage || 0;
        var cap = (pctRaw <= 1.0 && pctRaw > 0) ? Math.round(pctRaw * 100) : Math.round(pctRaw);
        cap = Math.max(0, Math.min(100, cap));
        var idx = Math.min(10, Math.max(0, Math.floor(cap / 10)));
        var icons = (bat.state === UPowerDeviceState.Charging) ? root.batteryChargingIcons : root.batteryDefaultIcons;
        return cap + " " + icons[idx];
    }

    // Network helper (via nmcli --rescan no + /proc/net/wireless dBm formula matching Waybar)
    Process {
        id: networkProc
        command: ["sh", "-c", "awk 'NR>2{gsub(/\\./,\"\",$4); print \"DBM:\"int($4)}' /proc/net/wireless 2>/dev/null ; nmcli -t -f IN-USE,SSID,SIGNAL dev wifi list --rescan no 2>/dev/null | grep '^*:' | head -n1 ; nmcli -t -f TYPE,STATE dev 2>/dev/null"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                var lines = this.text.split("\n");
                var wifiConn = false;
                var ssid = "";
                var sig = 0;
                var dbmSig = -1;
                var wiredConn = false;

                for (var i = 0; i < lines.length; i++) {
                    var line = lines[i].trim();
                    if (line.indexOf("DBM:") === 0) {
                        var dbm = parseInt(line.slice(4));
                        if (!isNaN(dbm) && dbm < 0)
                            dbmSig = Math.min(100, Math.max(0, 2 * (dbm + 100)));
                    } else if (line.indexOf("*:") === 0) {
                        var parts = line.split(":");
                        wifiConn = true;
                        sig = parseInt(parts[parts.length - 1]) || 0;
                        ssid = parts.slice(1, parts.length - 1).join(":");
                    } else if (line.indexOf("ethernet:connected") === 0) {
                        wiredConn = true;
                    }
                }
                root.netWifiConnected = wifiConn;
                root.netSsid = ssid;
                root.netSignal = (dbmSig >= 0) ? dbmSig : sig;
                root.netWiredConnected = wiredConn;
            }
        }
    }

    Timer {
        interval: 10000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            if (!networkProc.running)
                networkProc.running = true;
        }
    }

    function networkText(): string {
        if (root.netWifiConnected) {
            var idx = Math.min(4, Math.max(0, Math.floor(root.netSignal / 20)));
            return (root.netSsid !== "" ? root.netSsid + " " : "") + root.networkIcons[idx];
        }
        if (root.netWiredConnected)
            return "lan " + root.networkIcons[4];

        var devs = Networking.devices.values;
        for (var i = 0; i < devs.length; i++) {
            var d = devs[i];
            if (!d)
                continue;
            if (d.type === DeviceType.Wifi && d.connected) {
                var nets = d.networks ? d.networks.values : [];
                for (var j = 0; j < nets.length; j++) {
                    var n = nets[j];
                    if (n && n.connected) {
                        var s = n.signalStrength || 0;
                        var sigPct = (s <= 1.0) ? Math.round(s * 100) : Math.round(s);
                        var nidx = Math.min(4, Math.max(0, Math.floor(sigPct / 20)));
                        return (n.name ? n.name + " " : "") + root.networkIcons[nidx];
                    }
                }
            } else if (d.type === DeviceType.Wired && d.connected) {
                return "lan " + root.networkIcons[4];
            }
        }
        return "󰖪";
    }

    // Tailscale poller (every 5s, matches Waybar custom/tailscale)
    Process {
        id: tailscaleProc
        command: ["tailscale", "status", "--json"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    var connected = (data.BackendState === "Running");
                    var ip = "";
                    if (data.Self && data.Self.TailscaleIPs && data.Self.TailscaleIPs.length > 0)
                        ip = String(data.Self.TailscaleIPs[0]);
                    root.tailscaleConnected = connected;
                    root.tailscaleIp = ip;
                    root.tailscaleTooltip = connected
                        ? ("Tailscale: Connected (" + ip + ")")
                        : "Tailscale: Disconnected";
                } catch (e) {
                    root.tailscaleConnected = false;
                    root.tailscaleIp = "";
                    root.tailscaleTooltip = "Tailscale: Disconnected";
                }
            }
        }
    }

    Timer {
        interval: 5000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            if (!tailscaleProc.running)
                tailscaleProc.running = true;
        }
    }

    // Shared formatting helpers
    function toRoman(num): string {
        var lookup = {
            1: "i",
            2: "ii",
            3: "iii",
            4: "iv",
            5: "v",
            6: "vi",
            7: "vii",
            8: "viii",
            9: "ix",
            10: "x"
        };
        return lookup[num] || String(num);
    }

    function truncatedTitle(maxLen): string {
        var t = root.activeWindowTitle;
        if (!t && Hyprland.activeToplevel && Hyprland.activeToplevel.title)
            t = String(Hyprland.activeToplevel.title);
        if (!t)
            return "";
        if (t.length > maxLen)
            return t.slice(0, maxLen - 1) + "…";
        return t;
    }

    function format12Hour(dt): string {
        var h = dt.getHours() % 12;
        if (h === 0)
            h = 12;
        return (h < 10 ? "0" : "") + h;
    }

    function formatAmPm(dt): string {
        return dt.getHours() >= 12 ? "PM" : "AM";
    }

    function pad2(n): string {
        return (n < 10 ? "0" : "") + n;
    }

    function sortedWorkspacesForMonitor(screenInfo) {
        var all = Hyprland.workspaces.values;
        var list = [];
        for (var i = 0; i < all.length; i++) {
            var ws = all[i];
            if (!ws || ws.id <= 0)
                continue;
            if (!ws.monitor || !screenInfo || ws.monitor.name === screenInfo.name)
                list.push(ws);
        }
        list.sort(function (a, b) {
            return a.id - b.id;
        });
        return list;
    }

    function togglePopup(name, ipcMethod, extraEnv) {
        var method = ipcMethod || "close";
        var envPrefix = extraEnv ? (extraEnv + " ") : "";
        var cmd = "quickshell -c " + name + " ipc call " + name + " " + method
            + " || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) "
            + envPrefix + "quickshell --config " + name;
        Quickshell.execDetached(["sh", "-c", cmd]);
    }

    function launchFromTrayDrawer(name) {
        root.trayExpanded = false;
        var cmd = "quickshell -c " + name + " ipc call " + name + " close || "
            + "env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) quickshell --config " + name;
        Quickshell.execDetached(["sh", "-c", cmd]);
    }

    readonly property int trayCount: SystemTray.items ? SystemTray.items.values.length : 0

    Variants {
        model: Quickshell.screens

        delegate: Component {
            Item {
                id: screenWrapper
                required property var modelData

                readonly property var hyprMonitor: Hyprland.monitorFor(modelData)
                readonly property int activeWsId: {
                    if (hyprMonitor && hyprMonitor.activeWorkspace)
                        return hyprMonitor.activeWorkspace.id;
                    if (Hyprland.focusedWorkspace)
                        return Hyprland.focusedWorkspace.id;
                    return 1;
                }
                readonly property bool isWorkspacePill: root.wsCountsReady && (theme.floatingMode
                    ? ((root.workspaceWindowCounts[screenWrapper.activeWsId] || 0) === 0)
                    : ((root.workspaceTiledCounts[screenWrapper.activeWsId] || 0) === 0))
                readonly property bool isBarHovered: theme.floatingMode ? topBarHover.hovered : leftBarHover.hovered
                readonly property bool isWorkspaceEmpty: root.wallpaperSwitcherOpen
                    || (screenWrapper.isWorkspacePill && !screenWrapper.isBarHovered && !root.trayExpanded)
                readonly property var workspacesList: root.sortedWorkspacesForMonitor(modelData)
                readonly property color barBgColor: theme.glassEnabled
                    ? Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0.75)
                    : theme.bg
                readonly property color activeHighlightColor: Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.6)

                // =========================================================
                // LEFT BAR (Tiling Mode) — shrinks to 22x44 center time pin
                // when active workspace is empty, grows from center outward
                // =========================================================
                PanelWindow {
                    id: leftWin

                    screen: screenWrapper.modelData
                    visible: root.isVisible && !theme.floatingMode
                    color: "transparent"
                    focusable: false
                    exclusionMode: PanelWindow.ExclusionMode.Auto
                    WlrLayershell.namespace: "quickshell-bar"
                    WlrLayershell.layer: WlrLayer.Top
                    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
                    mask: Region {
                        item: leftBarBody
                    }

                    anchors {
                        left: true
                        top: true
                        bottom: true
                        right: false
                    }

                    margins {
                        left: 2
                        top: 2
                        bottom: 2
                        right: 0
                    }

                    implicitWidth: 22

                    Rectangle {
                        id: leftBarBody

                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: screenWrapper.isWorkspaceEmpty ? 44 : leftWin.height
                        color: screenWrapper.barBgColor
                        clip: true

                        HoverHandler {
                            id: leftBarHover
                        }

                        Behavior on height {
                            enabled: root.barAnimEnabled
                            NumberAnimation {
                                duration: 300
                                easing.type: Easing.InOutCubic
                            }
                        }

                        // Top section: Workspaces + Active Window Title
                        Column {
                            id: leftTopModules
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            spacing: 2
                            opacity: screenWrapper.isWorkspaceEmpty ? 0 : 1
                            visible: opacity > 0

                            Behavior on opacity {
                                enabled: root.barAnimEnabled
                                NumberAnimation {
                                    duration: 200
                                    easing.type: Easing.InOutCubic
                                }
                            }

                            // hyprland/workspaces (#workspaces { padding: 0 0 4px 0 })
                            Column {
                                width: parent.width
                                bottomPadding: 4
                                spacing: 0

                                Repeater {
                                    model: screenWrapper.workspacesList

                                    delegate: Rectangle {
                                        required property var modelData
                                        readonly property bool isActive: modelData.id === screenWrapper.activeWsId

                                        width: 22
                                        height: 16
                                        color: isActive ? screenWrapper.activeHighlightColor : "transparent"

                                        Text {
                                            anchors.centerIn: parent
                                            anchors.verticalCenterOffset: 1
                                            text: root.toRoman(modelData.id)
                                            color: isActive ? theme.bg : theme.fg_light
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: Hyprland.dispatch("workspace " + modelData.id)
                                        }
                                    }
                                }
                            }

                            // hyprland/window (#window { padding: 4px 0 }, rotate 270)
                            Item {
                                id: leftWindowBox
                                readonly property string titleStr: root.truncatedTitle(40)
                                visible: titleStr.length > 0
                                width: 22
                                height: visible ? Math.min(440, Math.ceil(leftWindowText.implicitWidth) + 8) : 0
                                clip: true

                                Text {
                                    id: leftWindowText
                                    anchors.centerIn: parent
                                    rotation: 90
                                    text: leftWindowBox.titleStr
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.letterSpacing: 0.25
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("workspace_popup", "close")
                                }
                            }
                        }

                        // Center section (Full mode): clock#date pinned to exact vertical center,
                        // with custom/layout anchored 2px above it so T/F never shifts date off-center
                        Item {
                            id: leftCenterLayoutBtn
                            anchors.bottom: leftCenterDate.top
                            anchors.bottomMargin: 2
                            anchors.left: parent.left
                            anchors.right: parent.right
                            height: 20
                            opacity: screenWrapper.isWorkspaceEmpty ? 0 : 1
                            visible: opacity > 0

                            Behavior on opacity {
                                enabled: root.barAnimEnabled
                                NumberAnimation {
                                    duration: 180
                                    easing.type: Easing.InOutCubic
                                }
                            }

                            Text {
                                anchors.centerIn: parent
                                anchors.verticalCenterOffset: 1
                                text: theme.floatingMode ? "F" : "T"
                                color: theme.accent
                                font.family: root.barFont
                                font.pointSize: root.barFontPointSize
                                font.hintingPreference: Font.PreferVerticalHinting
                                renderType: Text.NativeRendering
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: Quickshell.execDetached(["hyprctl", "layoutmode", "toggle"])
                            }
                        }

                        // clock#date (padding: 4px 0, 3 lines * 12px + 8px = 44px, exact vertical center)
                        Rectangle {
                            id: leftCenterDate
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.right: parent.right
                            height: 44
                            color: screenWrapper.activeHighlightColor
                            opacity: screenWrapper.isWorkspaceEmpty ? 0 : 1
                            visible: opacity > 0

                            Behavior on opacity {
                                enabled: root.barAnimEnabled
                                NumberAnimation {
                                    duration: 180
                                    easing.type: Easing.InOutCubic
                                }
                            }

                            Column {
                                anchors.centerIn: parent
                                spacing: 0

                                Repeater {
                                    model: [
                                        root.pad2(sysClock.date.getDate()),
                                        root.pad2(sysClock.date.getMonth() + 1),
                                        root.pad2(sysClock.date.getFullYear() % 100)
                                    ]

                                    delegate: Item {
                                        required property string modelData
                                        width: 22
                                        height: 12

                                        Text {
                                            anchors.centerIn: parent
                                            anchors.verticalCenterOffset: 1
                                            text: modelData
                                            color: theme.bg
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.togglePopup("notif_popup", "toggle")
                            }
                        }

                        // Center pin (Empty workspace mode): time-only vertical pin (22x44)
                        Rectangle {
                            id: leftCenterTimePin
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.right: parent.right
                            height: 44
                            color: screenWrapper.activeHighlightColor
                            opacity: screenWrapper.isWorkspaceEmpty ? 1 : 0
                            visible: opacity > 0
                            z: 2

                            Behavior on opacity {
                                enabled: root.barAnimEnabled
                                NumberAnimation {
                                    duration: 200
                                    easing.type: Easing.InOutCubic
                                }
                            }

                            Column {
                                anchors.centerIn: parent
                                spacing: 0

                                Repeater {
                                    model: [
                                        root.format12Hour(sysClock.date),
                                        root.pad2(sysClock.date.getMinutes()),
                                        root.formatAmPm(sysClock.date)
                                    ]

                                    delegate: Item {
                                        required property string modelData
                                        width: 22
                                        height: 12

                                        Text {
                                            anchors.centerIn: parent
                                            anchors.verticalCenterOffset: 1
                                            text: modelData
                                            color: theme.bg
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.togglePopup("sysmon_popup", "close", "QS_CENTER_PIN=1")
                            }
                        }

                        // Bottom section: tray_toggle, tailscale, network, pulseaudio, battery, clock
                        Column {
                            id: leftBottomModules
                            anchors.bottom: parent.bottom
                            anchors.left: parent.left
                            anchors.right: parent.right
                            spacing: 2
                            opacity: screenWrapper.isWorkspaceEmpty ? 0 : 1
                            visible: opacity > 0

                            Behavior on opacity {
                                enabled: root.barAnimEnabled
                                NumberAnimation {
                                    duration: 200
                                    easing.type: Easing.InOutCubic
                                }
                            }

                            // Expandable quick-popup icons toggled with more-arrow button
                            Column {
                                id: leftTrayDrawer

                                width: 22
                                spacing: 2
                                height: root.trayExpanded ? implicitHeight : 0
                                opacity: root.trayExpanded ? 1 : 0
                                visible: height > 0
                                clip: true

                                Behavior on height {
                                    enabled: root.barAnimEnabled
                                    NumberAnimation {
                                        duration: 200
                                        easing.type: Easing.InOutCubic
                                    }
                                }

                                Behavior on opacity {
                                    enabled: root.barAnimEnabled
                                    NumberAnimation {
                                        duration: 160
                                        easing.type: Easing.InOutCubic
                                    }
                                }

                                Repeater {
                                    model: [
                                        { popup: "bluetooth_popup", icon: "󰂯" },
                                        { popup: "brightness_popup", icon: "󰃠" },
                                        { popup: "colorscheme_popup", icon: "" },
                                        { popup: "emoji_popup", icon: "󰙃" },
                                        { popup: "media_popup", icon: "" }
                                    ]

                                    delegate: Item {
                                        required property var modelData
                                        width: 22
                                        height: 18

                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.icon
                                            color: leftTrayIconMouse.containsMouse ? theme.fg_light : theme.accent
                                            font.family: root.barFont
                                            font.pixelSize: 10
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            id: leftTrayIconMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.launchFromTrayDrawer(modelData.popup)
                                        }
                                    }
                                }
                            }

                            // Separate more-arrow toggle (expands quick-popup drawer only)
                            Item {
                                width: 22
                                height: 18

                                Text {
                                    anchors.centerIn: parent
                                    text: root.trayExpanded ? "" : ""
                                    color: leftArrowMouse.containsMouse ? theme.fg_light : theme.accent
                                    font.family: root.barFont
                                    font.pixelSize: 10
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: leftArrowMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.trayExpanded = !root.trayExpanded
                                }
                            }

                            // custom/tray_toggle (upright, padding: 4px 0)
                            Item {
                                visible: root.trayCount > 0
                                width: 22
                                height: visible ? 19 : 0

                                Text {
                                    anchors.centerIn: parent
                                    text: String(root.trayCount)
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.trayExpanded = false;
                                        root.togglePopup("tray_popup", "close");
                                    }
                                }
                            }

                            // custom/tailscale (rotate 270, padding: 4px 0)
                            Item {
                                id: leftTailscaleBox
                                width: 22
                                height: Math.ceil(leftTailscaleText.implicitWidth) + 8

                                Text {
                                    id: leftTailscaleText
                                    anchors.centerIn: parent
                                    rotation: 90
                                    text: "T"
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: leftTailscaleMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("network_popup", "close")
                                }

                                PopupWindow {
                                    anchor.item: leftTailscaleBox
                                    anchor.edges: Edges.Right
                                    anchor.gravity: Edges.Right
                                    anchor.margins.left: 4
                                    visible: leftTailscaleMouse.containsMouse && leftWin.visible && !screenWrapper.isWorkspaceEmpty
                                    color: "transparent"
                                    implicitWidth: leftTsTipText.implicitWidth + 12
                                    implicitHeight: leftTsTipText.implicitHeight + 8

                                    Rectangle {
                                        anchors.fill: parent
                                        color: theme.bg
                                        border.width: 1
                                        border.color: theme.accent
                                        radius: 0

                                        Text {
                                            id: leftTsTipText
                                            anchors.centerIn: parent
                                            text: root.tailscaleTooltip
                                            color: theme.accent
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }
                            }

                            // network (rotate 270, padding: 4px 0)
                            Item {
                                id: leftNetworkBox
                                width: 22
                                height: Math.ceil(leftNetworkText.implicitWidth) + 7

                                Text {
                                    id: leftNetworkText
                                    anchors.centerIn: parent
                                    rotation: 90
                                    text: root.networkText()
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("network_popup", "close")
                                }
                            }

                            // pulseaudio (rotate 270, padding: 4px 0)
                            Item {
                                id: leftAudioBox
                                width: 22
                                height: Math.ceil(leftAudioText.implicitWidth) + 7

                                Text {
                                    id: leftAudioText
                                    anchors.centerIn: parent
                                    rotation: 90
                                    text: root.audioText()
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("volume_popup", "close")
                                    onWheel: wheel => {
                                        if (wheel.angleDelta.y > 0)
                                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "volume", "up"]);
                                        else if (wheel.angleDelta.y < 0)
                                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "volume", "down"]);
                                    }
                                }
                            }

                            // battery (rotate 270, padding: 4px 0, hidden when full/plugged)
                            Item {
                                id: leftBatteryBox
                                visible: root.batteryVisible()
                                width: 22
                                height: visible ? Math.ceil(leftBatteryText.implicitWidth) + 7 : 0

                                Text {
                                    id: leftBatteryText
                                    anchors.centerIn: parent
                                    rotation: 90
                                    text: root.batteryText()
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("battery_popup", "close")
                                }
                            }

                            // clock (padding: 4px 0, 3 lines * 12px + 8px = 44px)
                            Rectangle {
                                width: 22
                                height: 44
                                color: screenWrapper.activeHighlightColor

                                Column {
                                    anchors.centerIn: parent
                                    spacing: 0

                                    Repeater {
                                        model: [
                                            root.format12Hour(sysClock.date),
                                            root.pad2(sysClock.date.getMinutes()),
                                            root.formatAmPm(sysClock.date)
                                        ]

                                        delegate: Item {
                                            required property string modelData
                                            width: 22
                                            height: 12

                                            Text {
                                                anchors.centerIn: parent
                                                anchors.verticalCenterOffset: 1
                                                text: modelData
                                                color: theme.bg
                                                font.family: root.barFont
                                                font.pointSize: root.barFontPointSize
                                                font.hintingPreference: Font.PreferVerticalHinting
                                                renderType: Text.NativeRendering
                                            }
                                        }
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("sysmon_popup", "close")
                                }
                            }
                        }
                    }
                }

                // =========================================================
                // TOP BAR (Floating Mode) — shrinks to top-center horizontal
                // time pill when active workspace is empty, grows outward
                // =========================================================
                PanelWindow {
                    id: topWin

                    screen: screenWrapper.modelData
                    visible: root.isVisible && theme.floatingMode
                    color: "transparent"
                    focusable: false
                    exclusionMode: PanelWindow.ExclusionMode.Auto
                    WlrLayershell.namespace: "quickshell-bar-top"
                    WlrLayershell.layer: WlrLayer.Top
                    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
                    mask: Region {
                        item: topBarBody
                    }

                    anchors {
                        top: true
                        left: true
                        right: true
                        bottom: false
                    }

                    margins {
                        top: 0
                        left: 2
                        right: 2
                        bottom: 0
                    }

                    implicitHeight: 20

                    Rectangle {
                        id: topBarBody

                        readonly property int pinWidth: Math.ceil(topPinClockText.implicitWidth) + 14

                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: screenWrapper.isWorkspaceEmpty ? pinWidth : topWin.width
                        color: screenWrapper.barBgColor
                        clip: true

                        HoverHandler {
                            id: topBarHover
                        }

                        Behavior on width {
                            enabled: root.barAnimEnabled
                            NumberAnimation {
                                duration: 300
                                easing.type: Easing.InOutCubic
                            }
                        }

                        // Left section: Workspaces, Layout, Window Title
                        Row {
                            id: topLeftModules
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            spacing: 4
                            opacity: screenWrapper.isWorkspaceEmpty ? 0 : 1
                            visible: opacity > 0

                            Behavior on opacity {
                                enabled: root.barAnimEnabled
                                NumberAnimation {
                                    duration: 200
                                    easing.type: Easing.InOutCubic
                                }
                            }

                            // hyprland/workspaces (#workspaces button { min-width: 17px; padding: 0 1px })
                            Row {
                                height: 20
                                spacing: 0

                                Repeater {
                                    model: screenWrapper.workspacesList

                                    delegate: Rectangle {
                                        required property var modelData
                                        readonly property bool isActive: modelData.id === screenWrapper.activeWsId

                                        width: Math.max(17, Math.ceil(topWsText.implicitWidth) + 2)
                                        height: 20
                                        color: isActive ? screenWrapper.activeHighlightColor : "transparent"

                                        Text {
                                            id: topWsText
                                            anchors.centerIn: parent
                                            anchors.verticalCenterOffset: 1
                                            text: root.toRoman(modelData.id)
                                            color: isActive ? theme.bg : theme.fg_light
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: Hyprland.dispatch("workspace " + modelData.id)
                                        }
                                    }
                                }
                            }

                            // custom/layout (padding: 0 4px)
                            Item {
                                width: Math.ceil(topLayoutText.implicitWidth) + 8
                                height: 20

                                Text {
                                    id: topLayoutText
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: theme.floatingMode ? "F" : "T"
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: Quickshell.execDetached(["hyprctl", "layoutmode", "toggle"])
                                }
                            }

                            // hyprland/window (padding: 0 4px)
                            Item {
                                readonly property string titleStr: root.truncatedTitle(60)
                                visible: titleStr.length > 0
                                width: visible ? (Math.ceil(topWindowText.implicitWidth) + 8) : 0
                                height: 20

                                Text {
                                    id: topWindowText
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: parent.titleStr
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("workspace_popup", "close")
                                }
                            }
                        }

                        // Center section (Full mode): clock#date (padding: 0 6px)
                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: Math.ceil(topDateText.implicitWidth) + 14
                            color: screenWrapper.activeHighlightColor
                            opacity: screenWrapper.isWorkspaceEmpty ? 0 : 1
                            visible: opacity > 0

                            Behavior on opacity {
                                enabled: root.barAnimEnabled
                                NumberAnimation {
                                    duration: 180
                                    easing.type: Easing.InOutCubic
                                }
                            }

                            Text {
                                id: topDateText
                                anchors.centerIn: parent
                                anchors.verticalCenterOffset: 1
                                text: root.pad2(sysClock.date.getDate()) + "/" + root.pad2(sysClock.date.getMonth() + 1) + "/" + root.pad2(sysClock.date.getFullYear() % 100)
                                color: theme.bg
                                font.family: root.barFont
                                font.pointSize: root.barFontPointSize
                                font.hintingPreference: Font.PreferVerticalHinting
                                renderType: Text.NativeRendering
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.togglePopup("notif_popup", "toggle")
                            }
                        }

                        // Center pin (Empty workspace mode): time-only horizontal pill
                        Rectangle {
                            id: topCenterTimePin
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: topBarBody.pinWidth
                            color: screenWrapper.activeHighlightColor
                            opacity: screenWrapper.isWorkspaceEmpty ? 1 : 0
                            visible: opacity > 0
                            z: 2

                            Behavior on opacity {
                                enabled: root.barAnimEnabled
                                NumberAnimation {
                                    duration: 200
                                    easing.type: Easing.InOutCubic
                                }
                            }

                            Text {
                                id: topPinClockText
                                anchors.centerIn: parent
                                anchors.verticalCenterOffset: 1
                                text: root.format12Hour(sysClock.date) + ":" + root.pad2(sysClock.date.getMinutes()) + " " + root.formatAmPm(sysClock.date)
                                color: theme.bg
                                font.family: root.barFont
                                font.pointSize: root.barFontPointSize
                                font.hintingPreference: Font.PreferVerticalHinting
                                renderType: Text.NativeRendering
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.togglePopup("sysmon_popup", "close", "QS_CENTER_PIN=1")
                            }
                        }

                        // Right section: tray_toggle, tailscale, network, pulseaudio, battery, clock
                        Row {
                            id: topRightModules
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            spacing: 4
                            opacity: screenWrapper.isWorkspaceEmpty ? 0 : 1
                            visible: opacity > 0

                            Behavior on opacity {
                                enabled: root.barAnimEnabled
                                NumberAnimation {
                                    duration: 200
                                    easing.type: Easing.InOutCubic
                                }
                            }

                            // Expandable quick-popup icons toggled with more-arrow button
                            Row {
                                id: topTrayDrawer

                                height: 20
                                spacing: 2
                                width: root.trayExpanded ? implicitWidth : 0
                                opacity: root.trayExpanded ? 1 : 0
                                visible: width > 0
                                clip: true

                                Behavior on width {
                                    enabled: root.barAnimEnabled
                                    NumberAnimation {
                                        duration: 200
                                        easing.type: Easing.InOutCubic
                                    }
                                }

                                Behavior on opacity {
                                    enabled: root.barAnimEnabled
                                    NumberAnimation {
                                        duration: 160
                                        easing.type: Easing.InOutCubic
                                    }
                                }

                                Repeater {
                                    model: [
                                        { popup: "bluetooth_popup", icon: "󰂯" },
                                        { popup: "brightness_popup", icon: "󰃠" },
                                        { popup: "colorscheme_popup", icon: "" },
                                        { popup: "emoji_popup", icon: "󰙃" },
                                        { popup: "media_popup", icon: "" }
                                    ]

                                    delegate: Item {
                                        required property var modelData
                                        width: 18
                                        height: 20

                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.icon
                                            color: topTrayIconMouse.containsMouse ? theme.fg_light : theme.accent
                                            font.family: root.barFont
                                            font.pixelSize: 10
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            id: topTrayIconMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.launchFromTrayDrawer(modelData.popup)
                                        }
                                    }
                                }
                            }

                            // Separate more-arrow toggle (expands quick-popup drawer only)
                            Item {
                                width: 18
                                height: 20

                                Text {
                                    anchors.centerIn: parent
                                    text: root.trayExpanded ? "" : ""
                                    color: topArrowMouse.containsMouse ? theme.fg_light : theme.accent
                                    font.family: root.barFont
                                    font.pixelSize: 10
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: topArrowMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.trayExpanded = !root.trayExpanded
                                }
                            }

                            // custom/tray_toggle (padding: 0 4px)
                            Item {
                                visible: root.trayCount > 0
                                width: visible ? (Math.ceil(topTrayText.implicitWidth) + 8) : 0
                                height: 20

                                Text {
                                    id: topTrayText
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: String(root.trayCount)
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.trayExpanded = false;
                                        root.togglePopup("tray_popup", "close");
                                    }
                                }
                            }

                            // custom/tailscale (padding: 0 4px)
                            Item {
                                id: topTailscaleBox
                                width: Math.ceil(topTailscaleText.implicitWidth) + 8
                                height: 20

                                Text {
                                    id: topTailscaleText
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: "T"
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: topTailscaleMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("network_popup", "close")
                                }

                                PopupWindow {
                                    anchor.item: topTailscaleBox
                                    anchor.edges: Edges.Bottom
                                    anchor.gravity: Edges.Bottom
                                    anchor.margins.top: 4
                                    visible: topTailscaleMouse.containsMouse && topWin.visible && !screenWrapper.isWorkspaceEmpty
                                    color: "transparent"
                                    implicitWidth: topTsTipText.implicitWidth + 12
                                    implicitHeight: topTsTipText.implicitHeight + 8

                                    Rectangle {
                                        anchors.fill: parent
                                        color: theme.bg
                                        border.width: 1
                                        border.color: theme.accent
                                        radius: 0

                                        Text {
                                            id: topTsTipText
                                            anchors.centerIn: parent
                                            text: root.tailscaleTooltip
                                            color: theme.accent
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }
                            }

                            // network (padding: 0 4px)
                            Item {
                                width: Math.ceil(topNetworkText.implicitWidth) + 8
                                height: 20

                                Text {
                                    id: topNetworkText
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: root.networkText()
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("network_popup", "close")
                                }
                            }

                            // pulseaudio (padding: 0 4px)
                            Item {
                                width: Math.ceil(topAudioText.implicitWidth) + 8
                                height: 20

                                Text {
                                    id: topAudioText
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: root.audioText()
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("volume_popup", "close")
                                    onWheel: wheel => {
                                        if (wheel.angleDelta.y > 0)
                                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "volume", "up"]);
                                        else if (wheel.angleDelta.y < 0)
                                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "volume", "down"]);
                                    }
                                }
                            }

                            // battery (padding: 0 4px)
                            Item {
                                visible: root.batteryVisible()
                                width: visible ? (Math.ceil(topBatteryText.implicitWidth) + 8) : 0
                                height: 20

                                Text {
                                    id: topBatteryText
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: root.batteryText()
                                    color: theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("battery_popup", "close")
                                }
                            }

                            // clock (padding: 0 6px)
                            Rectangle {
                                width: Math.ceil(topClockText.implicitWidth) + 14
                                height: 20
                                color: screenWrapper.activeHighlightColor

                                Text {
                                    id: topClockText
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: root.format12Hour(sysClock.date) + ":" + root.pad2(sysClock.date.getMinutes()) + " " + root.formatAmPm(sysClock.date)
                                    color: theme.bg
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.togglePopup("sysmon_popup", "close")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
