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
import Quickshell.Widgets
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    property bool barEnabled: true
    property bool widgetsVisible: true
    property bool ipcHidden: Quickshell.env("APOS_BAR_START_HIDDEN") === "1"
    readonly property bool isVisible: root.barEnabled && root.widgetsVisible && !root.ipcHidden

    readonly property string barFont: "FiraCode Nerd Font"
    readonly property real barFontPointSize: 7.2

    // Active window title & Hyprland monitor/workspace/client snapshots (for empty/floating-only pill mode)
    property string activeWindowTitle: ""
    property var monitorActiveWs: ({})
    property string focusedMonitorName: ""
    property var hyprWorkspaces: []
    property var workspaceWindowCounts: ({})
    property var workspaceTiledCounts: ({})
    property bool wsCountsReady: false
    property bool wsCountsPending: false
    property bool barAnimEnabled: false
    property bool wallpaperSwitcherOpen: false
    property bool sysTrayExpanded: false
    property bool caffeineActive: false
    property string worldClockScreen: ""
    property string stashGalleryScreen: ""
    property string barBgMode: ""
    property bool glassSyncReady: false

    // Network status (polled via nmcli --rescan no + /proc/net/wireless dBm formula)
    property bool netWifiConnected: false
    property bool netWiredConnected: false
    property string netSsid: ""
    property int netSignal: 0

    property var vpnStatus: ({})
    readonly property bool warpConnected: vpnStatus.warp_connected ?? false
    readonly property bool vpnConnected: warpConnected || (vpnStatus.tailscale_connected ?? false)
    readonly property string vpnTooltip: {
        if (warpConnected)
            return "Cloudflare WARP: Connected";
        if (vpnStatus.tailscale_connected)
            return vpnStatus.tailscale_ip ? "Tailscale: Connected (" + vpnStatus.tailscale_ip + ")" : "Tailscale: Connected";
        if (vpnStatus.warp_state === "connecting")
            return "Cloudflare WARP: Connecting…";
        if (vpnStatus.tailscale_state === "NeedsLogin")
            return "Tailscale: Sign in required";
        return "VPN disconnected";
    }

    // Audio defaults (matching Waybar config)
    readonly property var ignoredSinks: ["Easy Effects Sink"]
    readonly property var defaultAudioIcons: ["", "󰕾"]
    readonly property var networkIcons: ["󰤯", "󰤟", "󰤢", "󰤥", "󰤨"]
    readonly property var batteryDefaultIcons: ["󰂎", "󰁺", "󰁻", "󰁼", "󰁽", "󰁾", "󰁿", "󰂀", "󰂁", "󰂂", "󰁹"]
    readonly property var batteryChargingIcons: ["󰢟", "󰢜", "󰂆", "󰂇", "󰂈", "󰢝", "󰂉", "󰢞", "󰂊", "󰂋", "󰂅"]

    signal closeAllTooltips

    Theme {
        id: theme
    }

    UpdateStatus {
        id: updater
    }

    StashActivity {
        id: stashActivityModel
        previews: stashActivityPopup.opened
    }

    StashActivityPopup {
        id: stashActivityPopup
        activity: stashActivityModel
        themeObj: theme
        fontFamily: root.barFont
        barExpanded: root.isVisible && (!root.wallpaperSwitcherOpen || root.stashGalleryScreen === targetScreen?.name)
        onOpenGallery: screenName => root.toggleStash(screenName)
    }

    SystemClock {
        id: sysClock
        precision: SystemClock.Minutes
    }

    WeatherFeed {
        id: weather
    }

    FileView {
        path: root.homeDir + "/.cache/caffeine-active"
        watchChanges: true
        printErrors: false
        onLoaded: root.caffeineActive = true
        onLoadFailed: root.caffeineActive = false
        onFileChanged: reload()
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
        command: ["sh", "-c", "hyprctl monitors -j; printf '\\n---HYPR_SPLIT---\\n'; hyprctl workspaces -j; printf '\\n---HYPR_SPLIT---\\n'; hyprctl clients -j"]
        running: false

        onRunningChanged: {
            if (!running && root.wsCountsPending) {
                root.wsCountsPending = false;
                running = true;
            }
        }

        stdout: StdioCollector {
            onStreamFinished: {
                var sections = this.text.split("\n---HYPR_SPLIT---\n");
                if (sections.length >= 1) {
                    try {
                        var monitors = JSON.parse(sections[0]);
                        if (Array.isArray(monitors)) {
                            var activeMap = {};
                            var focusedMon = "";
                            for (var m = 0; m < monitors.length; m++) {
                                var mon = monitors[m];
                                if (!mon || !mon.name)
                                    continue;
                                if (mon.activeWorkspace && typeof mon.activeWorkspace.id === "number" && mon.activeWorkspace.id > 0)
                                    activeMap[mon.name] = mon.activeWorkspace.id;
                                if (mon.focused)
                                    focusedMon = mon.name;
                            }
                            if (focusedMon === "" && monitors.length > 0 && monitors[0] && monitors[0].name)
                                focusedMon = monitors[0].name;
                            root.monitorActiveWs = activeMap;
                            root.focusedMonitorName = focusedMon;
                        }
                    } catch (e) {}
                }
                if (sections.length >= 2) {
                    try {
                        var workspaces = JSON.parse(sections[1]);
                        if (Array.isArray(workspaces)) {
                            var wsList = [];
                            for (var w = 0; w < workspaces.length; w++) {
                                var ws = workspaces[w];
                                if (!ws || typeof ws.id !== "number" || ws.id <= 0)
                                    continue;
                                wsList.push({
                                    id: ws.id,
                                    name: String(ws.name || ws.id),
                                    monitorName: String(ws.monitor || "")
                                });
                            }
                            wsList.sort(function (a, b) {
                                return a.id - b.id;
                            });
                            root.hyprWorkspaces = wsList;
                        }
                    } catch (e) {}
                }
                if (sections.length >= 3) {
                    try {
                        var list = JSON.parse(sections[2]);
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

            if (event.name === "aposwebappvisibility" || event.name === "openwindow" || event.name === "closewindow" || event.name === "movewindow" || event.name === "movewindowv2" || event.name === "changefloatingmode" || event.name === "workspace" || event.name === "workspacev2" || event.name === "createworkspace" || event.name === "createworkspacev2" || event.name === "destroyworkspace" || event.name === "destroyworkspacev2" || event.name === "moveworkspace" || event.name === "moveworkspacev2" || event.name === "renameworkspace" || event.name === "focusedmon" || event.name === "focusedmonv2" || event.name === "monitoradded" || event.name === "monitoraddedv2" || event.name === "monitorremoved" || event.name === "monitorremovedv2" || event.name === "configreloaded") {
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

    FileView {
        id: barBgModeWatcher
        path: "file://" + root.homeDir + "/.cache/quickshell/bar_bg_mode"
        watchChanges: true
        printErrors: false
        onLoaded: {
            var v = barBgModeWatcher.text().trim();
            root.barBgMode = (v === "opaque" || v === "glass" || v === "transparent") ? v : "";
        }
        onLoadFailed: root.barBgMode = ""
        onFileChanged: reload()
    }

    Timer {
        interval: 300
        running: true
        repeat: false
        onTriggered: root.glassSyncReady = true
    }

    Connections {
        target: theme
        function onGlassEnabledChanged() {
            if (!root.glassSyncReady)
                return;
            var mode = theme.glassEnabled ? "glass" : "opaque";
            root.barBgMode = mode;
            Quickshell.execDetached(["sh", "-c", "mkdir -p \"$1\" && printf %s \"$2\" > \"$1/bar_bg_mode\"", "bar-bg-mode", root.homeDir + "/.cache/quickshell", mode]);
        }
    }

    IpcHandler {
        target: "bar"

        function ping(): string {
            return "pong";
        }

        function authorizeUpdate(path: string, mode: string): string {
            const focused = root.focusedMonitorName || Hyprland.focusedMonitor?.name;
            const screen = Quickshell.screens.find(screen => screen.name === focused) || Quickshell.screens[0];
            if (!screen || authorization.isOpen || !authorization.acceptsPath(path))
                return "unavailable";
            root.closeAllTooltips();
            trayOptionsPopup.closePopup();
            authorization.open(screen, path, mode);
            return "ready";
        }

        function desktopReady(): string {
            if (!root.isVisible)
                return "hidden";
            return Quickshell.screens.length > 0 && root.wsCountsReady ? "ready" : "starting";
        }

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

        function worldClockOpen(screen: string): void {
            root.worldClockScreen = screen;
        }

        function worldClockClose(screen: string): void {
            if (root.worldClockScreen === screen)
                root.worldClockScreen = "";
        }

        function stashToggle(): void {
            root.toggleStash(root.focusedMonitorName || Hyprland.focusedMonitor?.name || Quickshell.screens[0]?.name || "");
        }

        function stashOpen(screen: string): void {
            root.stashGalleryScreen = screen;
            root.closeAllTooltips();
            trayOptionsPopup.closePopup();
        }

        function stashClose(screen: string): void {
            if (root.stashGalleryScreen === screen)
                root.stashGalleryScreen = "";
        }

        function trayClose(): void {
            root.sysTrayExpanded = false;
            root.closeAllTooltips();
            trayOptionsPopup.closePopup();
        }

        function toggleSysTray(): void {
            if (root.trayCount === 0)
                return;
            root.sysTrayExpanded = !root.sysTrayExpanded;
            if (!root.sysTrayExpanded)
                trayOptionsPopup.closePopup();
        }

        function openTrayIndex(idx: int): void {
            var items = root.trayItems;
            if (idx < 0 || idx >= items.length)
                return;
            root.sysTrayExpanded = true;
            var itemObj = items[idx];
            var screenObj = Quickshell.screens.length > 0 ? Quickshell.screens[0] : null;
            if (!screenObj)
                return;
            var approxPos = theme.floatingMode ? (screenObj.width - 180) : (screenObj.height - 190);
            if (itemObj.hasMenu)
                trayOptionsPopup.openFor(screenObj, itemObj, approxPos);
            else
                itemObj.activate();
        }
    }

    AuthorizePopup {
        id: authorization
        themeObj: theme
        barFont: root.barFont
    }

    TrayOptionsPopup {
        id: trayOptionsPopup
        themeObj: theme
        barFont: root.barFont
        onIsOpenChanged: root.refreshDrawerAutoCollapse()
    }

    property int hoveredDrawerCount: 0

    onSysTrayExpandedChanged: refreshDrawerAutoCollapse()

    Timer {
        id: drawerAutoCollapseTimer
        interval: 4500
        repeat: false
        onTriggered: {
            if (root.hoveredDrawerCount > 0 || trayOptionsPopup.isOpen) {
                drawerAutoCollapseTimer.restart();
                return;
            }
            root.sysTrayExpanded = false;
            root.closeAllTooltips();
        }
    }

    function refreshDrawerAutoCollapse() {
        if (!root.sysTrayExpanded) {
            drawerAutoCollapseTimer.stop();
            return;
        }
        if (root.hoveredDrawerCount > 0 || trayOptionsPopup.isOpen)
            drawerAutoCollapseTimer.stop();
        else
            drawerAutoCollapseTimer.restart();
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

    property var outputProfiles: ({})

    Process {
        id: dspRead
        command: ["pw-metadata", "-n", "apos-audio"]
        running: true

        stdout: StdioCollector {
            onStreamFinished: {
                var currentMetadataId = (this.text.match(/^Found "apos-audio" metadata (\d+)$/m) || [])[1] || "";
                if (dspSubscribe.boundMetadataId !== "" && currentMetadataId !== dspSubscribe.boundMetadataId)
                    dspSubscribe.running = false;
                var profiles = {};
                var lines = this.text.split("\n");
                for (var i = 0; i < lines.length; i++) {
                    var entry = lines[i].match(/key:'(active\.[^']+)' value:'(.*)' type:'Spa:String:JSON'/);
                    if (!entry)
                        continue;
                    try {
                        profiles[entry[1].slice(7)] = JSON.parse(entry[2]);
                    } catch (error) {
                        console.warn("Could not read audio profile: " + error);
                    }
                }
                root.outputProfiles = profiles;
            }
        }
    }

    Process {
        id: dspSubscribe
        property string boundMetadataId: ""
        command: ["pw-metadata", "-m", "-n", "apos-audio"]
        running: true
        onExited: {
            boundMetadataId = "";
            profileRefresh.restart();
            restartDspSubscription.restart();
        }

        stdout: SplitParser {
            onRead: line => {
                var bound = line.match(/^Found "apos-audio" metadata (\d+)$/);
                if (bound)
                    dspSubscribe.boundMetadataId = bound[1];
                if (/key:'active\.[^']+'/.test(line))
                    profileRefresh.restart();
            }
        }
    }

    Timer {
        id: restartDspSubscription
        interval: 500
        onTriggered: dspSubscribe.running = true
    }

    Timer {
        id: profileRefresh
        interval: 150
        onTriggered: {
            if (dspRead.running)
                restart();
            else
                dspRead.running = true;
        }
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

    function activeAudioOverdriveBonus(): int {
        var sink = root.activeAudioSink;
        if (!sink)
            return 0;
        var prof = root.outputProfiles ? root.outputProfiles[sink.name] : null;
        var od = prof ? String(prof.overdrive || "off") : "off";
        if (od === "50")
            return 50;
        if (od === "25")
            return 25;
        return 0;
    }

    function isAudioOverdrive(): bool {
        var sink = root.activeAudioSink;
        if (!sink || !sink.audio || sink.audio.muted)
            return false;
        var raw = sink.audio.volume || 0;
        return raw > 1.005 || root.activeAudioOverdriveBonus() > 0;
    }

    function effectiveAudioPercent(): int {
        var sink = root.activeAudioSink;
        if (!sink || !sink.audio)
            return 0;
        var raw = sink.audio.volume || 0;
        var baseVol = raw > 1 ? Math.round(raw * 100) : Math.round(Math.pow(Math.max(0, raw), 3.0 / 1.6) * 100);
        var bonus = root.activeAudioOverdriveBonus();
        if (bonus > 0 && raw <= 1 && baseVol >= 100)
            return 100 + bonus;
        return baseVol;
    }

    function audioParts() {
        var sink = root.activeAudioSink;
        if (!sink || !sink.audio || sink.audio.muted)
            return {
                pct: "",
                icon: ""
            };

        var vol = root.effectiveAudioPercent();
        var bonus = root.activeAudioOverdriveBonus();
        var volStr = (bonus > 0 && vol < 100) ? (vol + "+") : String(vol);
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
            return {
                pct: "",
                icon: icon + ""
            };
        return {
            pct: volStr,
            icon: icon
        };
    }

    function audioPercentText(): string {
        return root.audioParts().pct;
    }

    function audioIconText(): string {
        return root.audioParts().icon;
    }

    function audioText(): string {
        var parts = root.audioParts();
        return parts.pct !== "" ? (parts.pct + " " + parts.icon) : parts.icon;
    }

    function audioTooltipName(): string {
        var sink = root.activeAudioSink;
        var base = "";
        if (!sink || !sink.audio)
            base = "Audio · Unavailable";
        else if (sink.audio.muted)
            base = "Volume · Muted";
        else {
            var vol = root.effectiveAudioPercent();
            var bonus = root.activeAudioOverdriveBonus();
            if (vol > 100)
                base = "Volume · " + vol + "% (Overdrive)";
            else if (bonus > 0)
                base = "Volume · " + vol + "% (+" + bonus + "% Overdrive)";
            else
                base = "Volume · " + vol + "%";
        }
        return root.mediaPlaying ? (base + " · " + root.mediaTooltipName()) : base;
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

    function batteryTooltipName(): string {
        var bat = root.batteryDevice;
        if (!bat || !bat.isPresent)
            return "Battery";
        var pctRaw = bat.percentage || 0;
        var cap = (pctRaw <= 1.0 && pctRaw > 0) ? Math.round(pctRaw * 100) : Math.round(pctRaw);
        return "Battery · " + Math.max(0, Math.min(100, cap)) + "%";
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

    function networkTooltipName(): string {
        if (root.netWifiConnected)
            return "Wi-Fi · " + (root.netSsid !== "" ? root.netSsid + " (" + root.netSignal + "%)" : (root.netSignal + "%"));
        if (root.netWiredConnected)
            return "Ethernet · Connected";
        return "Network · Disconnected";
    }

    Process {
        id: vpnStatusProc
        command: [root.homeDir + "/.config/quickshell/network_popup/get_network_status", "--vpn-status"]

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.vpnStatus = JSON.parse(text);
                } catch (_) {
                    root.vpnStatus = {};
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
            if (!vpnStatusProc.running)
                vpnStatusProc.running = true;
        }
    }

    // Active playing media metadata & album art (near volume indicator)
    property bool mediaPlaying: false
    property string mediaTitle: ""
    property string mediaArtist: ""
    property string mediaPlayer: ""
    property string mediaArtUrl: ""

    function refreshMediaStatus() {
        if (!mediaStatusProc.running)
            mediaStatusProc.running = true;
    }

    function toggleMediaPlayPause() {
        Quickshell.execDetached(["playerctl", "play-pause"]);
        mediaQuickRefreshTimer.restart();
    }

    function mediaTooltipName(): string {
        if (!root.mediaPlaying)
            return "Media";
        var label = root.mediaTitle !== "" ? root.mediaTitle : "Now Playing";
        if (root.mediaArtist !== "")
            label += " · " + root.mediaArtist;
        if (root.mediaPlayer !== "")
            label += " (" + root.mediaPlayer + ")";
        return label;
    }

    Process {
        id: mediaStatusProc
        command: [root.homeDir + "/.config/quickshell/volume_popup/get_audio_status"]

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(text);
                    var m = data ? data.media : null;
                    if (m && m.status === "Playing" && m.art_url && String(m.art_url).trim() !== "") {
                        root.mediaPlaying = true;
                        root.mediaTitle = m.title || "";
                        root.mediaArtist = m.artist || "";
                        root.mediaPlayer = m.player || "";
                        root.mediaArtUrl = String(m.art_url).trim();
                    } else {
                        root.mediaPlaying = false;
                        root.mediaTitle = "";
                        root.mediaArtist = "";
                        root.mediaPlayer = "";
                        root.mediaArtUrl = "";
                    }
                } catch (_) {
                    root.mediaPlaying = false;
                    root.mediaTitle = "";
                    root.mediaArtist = "";
                    root.mediaPlayer = "";
                    root.mediaArtUrl = "";
                }
            }
        }
    }

    FileView {
        id: currentMediaSourceFile
        path: "file:///tmp/quickshell_current_media_player"
        watchChanges: true
        onFileChanged: root.refreshMediaStatus()
    }

    Timer {
        id: mediaQuickRefreshTimer
        interval: 180
        repeat: false
        onTriggered: root.refreshMediaStatus()
    }

    Timer {
        interval: 2000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: root.refreshMediaStatus()
    }

    Component {
        id: mediaArtCircleComp

        Item {
            anchors.fill: parent

            ClippingRectangle {
                anchors.centerIn: parent
                width: 12
                height: 12
                radius: 0
                border.width: 0
                color: "transparent"

                Image {
                    id: mediaArtImage
                    anchors.fill: parent
                    source: root.mediaArtUrl
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: !root.mediaArtUrl.startsWith("file://")
                    smooth: true
                }

                Text {
                    anchors.centerIn: parent
                    text: "󰎆"
                    color: theme.accent
                    font.family: root.barFont
                    font.pixelSize: 8
                    visible: mediaArtImage.status !== Image.Ready
                    renderType: Text.NativeRendering
                }
            }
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
        if (root.hyprWorkspaces.length > 0) {
            var list = [];
            for (var i = 0; i < root.hyprWorkspaces.length; i++) {
                var ws = root.hyprWorkspaces[i];
                if (!ws || ws.id <= 0)
                    continue;
                if (!ws.monitorName || !screenInfo || ws.monitorName === screenInfo.name)
                    list.push(ws);
            }
            return list;
        }
        var all = Hyprland.workspaces.values;
        var fallback = [];
        for (var j = 0; j < all.length; j++) {
            var hws = all[j];
            if (!hws || hws.id <= 0)
                continue;
            if (!hws.monitor || !screenInfo || hws.monitor.name === screenInfo.name)
                fallback.push(hws);
        }
        fallback.sort(function (a, b) {
            return a.id - b.id;
        });
        return fallback;
    }

    function togglePopup(name, ipcMethod, extraEnv) {
        root.closeAllTooltips();
        trayOptionsPopup.closePopup();
        stashActivityPopup.closePopup();
        var method = ipcMethod || "close";
        var envPrefix = extraEnv ? (extraEnv + " ") : "";
        var cmd = "quickshell -c " + name + " ipc call " + name + " " + method + " || env QS_LAYOUT_MODE=$(cat ~/.cache/hypr_layout_mode 2>/dev/null) " + envPrefix + "quickshell --config " + name;
        Quickshell.execDetached(["sh", "-c", cmd]);
    }

    function toggleWorldClock(screen, anchor) {
        root.closeAllTooltips();
        trayOptionsPopup.closePopup();
        Quickshell.execDetached(["sh", "-c", 'quickshell -c world_clock_popup ipc call world_clock_popup close || exec env QS_WORLD_SCREEN="$1" QS_WORLD_ANCHOR="$2" QS_LAYOUT_MODE="$3" quickshell -c world_clock_popup', "world-clock", screen.name, String(Math.round(anchor)), theme.floatingMode ? "floating" : "tiling"]);
    }

    function toggleStash(screenName) {
        root.closeAllTooltips();
        trayOptionsPopup.closePopup();
        stashActivityPopup.closePopup();
        Quickshell.execDetached(["sh", "-c", 'quickshell -c stash_gallery ipc call stash_gallery close || exec env QS_STASH_SCREEN="$1" QS_LAYOUT_MODE="$2" quickshell --no-duplicate -c stash_gallery', "stash-gallery", screenName, theme.floatingMode ? "floating" : "tiling"]);
    }

    function toggleLibrary(screenName) {
        root.closeAllTooltips();
        trayOptionsPopup.closePopup();
        stashActivityPopup.closePopup();
        Quickshell.execDetached(["sh", "-c", 'quickshell -c library_popup ipc call library_popup close || exec env QS_LIBRARY_SCREEN="$1" QS_LAYOUT_MODE="$2" quickshell --no-duplicate -c library_popup', "library", screenName, theme.floatingMode ? "floating" : "tiling"]);
    }

    function toggleStashActivity(screen) {
        root.closeAllTooltips();
        trayOptionsPopup.closePopup();
        stashActivityPopup.toggle(screen);
    }

    function activateCenterIndicator(indicator, button, screen, window, vertical) {
        if (indicator === "layout") {
            Quickshell.execDetached(["hyprctl", "layoutmode", "toggle"]);
        } else if (indicator === "caffeine") {
            Quickshell.execDetached([root.homeDir + "/.config/quickshell/brightness_popup/caffeine"]);
        } else if (indicator === "stash") {
            root.toggleStashActivity(screen);
        } else {
            const position = button.mapToItem(window.contentItem, button.width / 2, button.height / 2);
            root.toggleWorldClock(screen, (vertical ? position.y : position.x) + 2);
        }
    }

    function handleSysTrayClick(screenObj, itemObj, mouseButton, anchorPosInBar) {
        root.closeAllTooltips();
        if (!itemObj)
            return;
        if (mouseButton === Qt.MiddleButton) {
            trayOptionsPopup.closePopup();
            itemObj.secondaryActivate();
            return;
        }
        if (mouseButton === Qt.RightButton) {
            if (itemObj.hasMenu)
                trayOptionsPopup.openFor(screenObj, itemObj, anchorPosInBar);
            else
                itemObj.secondaryActivate();
            return;
        }
        if (itemObj.hasMenu && !isWebAppTrayItem(itemObj))
            trayOptionsPopup.openFor(screenObj, itemObj, anchorPosInBar);
        else
            itemObj.activate();
    }

    function isWebAppTrayItem(item) {
        return item && (item.id === "apos-whatsapp" || item.id === "apos-youtube-music");
    }

    function trayClickHint(item) {
        if (isWebAppTrayItem(item))
            return "Click to open · Right-click for options";
        return item.hasMenu ? "Click for options" : "Click to activate";
    }

    readonly property var trayItems: SystemTray.items ? SystemTray.items.values : []
    readonly property int trayCount: root.trayItems.length
    readonly property var visibleTrayItems: root.sysTrayExpanded ? root.trayItems : []

    Variants {
        model: Quickshell.screens

        delegate: Component {
            Item {
                id: screenWrapper
                required property var modelData

                readonly property var hyprMonitor: Hyprland.monitorFor(modelData)
                readonly property int activeWsId: {
                    var monWs = root.monitorActiveWs[modelData.name];
                    if (typeof monWs === "number" && monWs > 0)
                        return monWs;
                    if (hyprMonitor && hyprMonitor.activeWorkspace)
                        return hyprMonitor.activeWorkspace.id;
                    if (Hyprland.focusedWorkspace)
                        return Hyprland.focusedWorkspace.id;
                    return 1;
                }
                readonly property bool isWorkspacePill: root.wsCountsReady && (theme.floatingMode ? ((root.workspaceWindowCounts[screenWrapper.activeWsId] || 0) === 0) : ((root.workspaceTiledCounts[screenWrapper.activeWsId] || 0) === 0))
                readonly property bool isBarHovered: theme.floatingMode ? topBarHover.hovered : leftBarHover.hovered
                property bool barHoverHeld: false
                readonly property bool stashAttached: root.stashGalleryScreen === modelData.name
                readonly property bool authorizing: authorization.isOpen && authorization.targetScreen === modelData
                readonly property bool isWorkspaceEmpty: !stashAttached && (root.wallpaperSwitcherOpen || (screenWrapper.isWorkspacePill && stashActivityModel.count === 0 && !screenWrapper.barHoverHeld && !root.sysTrayExpanded && !trayOptionsPopup.isOpen))
                onIsBarHoveredChanged: {
                    if (isBarHovered) {
                        barCollapseTimer.stop();
                        barHoverHeld = true;
                    } else if (barHoverHeld) {
                        barCollapseTimer.restart();
                    }
                }
                onIsWorkspaceEmptyChanged: {
                    leftTooltip.clearNow();
                    topTooltip.clearNow();
                }

                Timer {
                    id: barCollapseTimer
                    interval: 850
                    onTriggered: screenWrapper.barHoverHeld = false
                }

                Bar.BarAttachment {
                    screenName: screenWrapper.modelData.name
                    barExpanded: root.isVisible && !screenWrapper.isWorkspaceEmpty
                }

                Connections {
                    function onCloseAllTooltips() {
                        leftTooltip.clearNow();
                        topTooltip.clearNow();
                    }

                    target: root
                }
                readonly property var workspacesList: root.sortedWorkspacesForMonitor(modelData)
                readonly property string effectiveBarBgMode: (root.barBgMode === "opaque" || root.barBgMode === "glass" || root.barBgMode === "transparent") ? root.barBgMode : (theme.glassEnabled ? "glass" : "opaque")
                readonly property color barBgColor: effectiveBarBgMode === "transparent" ? Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0) : (effectiveBarBgMode === "glass" ? Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0.75) : theme.bg)
                readonly property color activeHighlightColor: Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.6)
                readonly property color activeHoverTextColor: Qt.tint(theme.bg, Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, 0.18))

                // =========================================================
                // LEFT BAR (Tiling Mode) — shrinks to 22x44 center time pin
                // when active workspace is empty, grows from center outward
                // =========================================================
                BarTooltip {
                    id: leftTooltip
                    themeObj: theme
                    barFont: root.barFont
                    barWin: leftWin
                    barBody: leftBarBody
                    verticalBar: true
                }

                BarTooltip {
                    id: topTooltip
                    themeObj: theme
                    barFont: root.barFont
                    barWin: topWin
                    barBody: topBarBody
                    verticalBar: false
                }

                PanelWindow {
                    id: leftWin

                    screen: screenWrapper.modelData
                    visible: (root.isVisible || screenWrapper.authorizing) && !theme.floatingMode
                    onVisibleChanged: {
                        if (!visible)
                            leftTooltip.clearNow();
                    }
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

                        readonly property int pinIndicatorsExtent: root.wallpaperSwitcherOpen ? 0 : leftCenterIndicators.activeExtent
                        readonly property int weatherExtent: weather.available ? leftWeather.implicitHeight : 0

                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: screenWrapper.isWorkspaceEmpty ? leftCenterTimePin.height + pinIndicatorsExtent + weatherExtent : leftWin.height
                        color: screenWrapper.barBgColor
                        clip: true

                        Behavior on color {
                            enabled: root.barAnimEnabled
                            ColorAnimation {
                                duration: 180
                                easing.type: Easing.InOutCubic
                            }
                        }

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
                                        id: leftWsItem
                                        required property var modelData
                                        readonly property bool isActive: modelData.id === screenWrapper.activeWsId

                                        width: 22
                                        height: 16
                                        color: isActive ? screenWrapper.activeHighlightColor : "transparent"

                                        Text {
                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 110
                                                }
                                            }
                                            anchors.centerIn: parent
                                            anchors.verticalCenterOffset: 1
                                            text: root.toRoman(modelData.id)
                                            color: isActive ? (leftWsMouse.containsMouse ? screenWrapper.activeHoverTextColor : theme.bg) : (leftWsMouse.containsMouse ? theme.accent : theme.fg_light)
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            id: leftWsMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onEntered: leftTooltip.showFor(leftWsItem, "Workspace " + root.toRoman(modelData.id), "SUPER+" + (modelData.id % 10))
                                            onExited: leftTooltip.hideFor(leftWsItem)
                                            onClicked: {
                                                leftTooltip.clearNow();
                                                Hyprland.dispatch("hl.dsp.focus({ workspace = " + modelData.id + " })");
                                            }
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
                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 110
                                        }
                                    }
                                    anchors.centerIn: parent
                                    rotation: 90
                                    text: leftWindowBox.titleStr
                                    color: leftWindowMouse.containsMouse ? theme.fg : theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.letterSpacing: 0.25
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: leftWindowMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: leftTooltip.showFor(leftWindowBox, "Workspaces", "SUPER+SPACE")
                                    onExited: leftTooltip.hideFor(leftWindowBox)
                                    onClicked: root.togglePopup("workspace_popup", "close")
                                }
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
                                anchors.top: parent.top
                                anchors.topMargin: 4
                                anchors.horizontalCenter: parent.horizontalCenter
                                spacing: 0

                                Repeater {
                                    model: [root.pad2(sysClock.date.getDate()), root.pad2(sysClock.date.getMonth() + 1), root.pad2(sysClock.date.getFullYear() % 100)]

                                    delegate: Item {
                                        required property string modelData
                                        width: 22
                                        height: 12

                                        Text {
                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 110
                                                }
                                            }
                                            anchors.centerIn: parent
                                            anchors.verticalCenterOffset: 1
                                            text: modelData
                                            color: leftDateMouse.containsMouse ? screenWrapper.activeHoverTextColor : theme.bg
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }
                            }

                            MouseArea {
                                id: leftDateMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: leftTooltip.showFor(leftCenterDate, "Notifications", "SUPER+SHIFT+N")
                                onExited: leftTooltip.hideFor(leftCenterDate)
                                onClicked: root.togglePopup("notif_popup", "toggle")
                            }
                        }

                        CenterIndicators {
                            id: leftCenterIndicators
                            anchors.bottom: screenWrapper.isWorkspaceEmpty ? leftCenterTimePin.top : leftCenterDate.top
                            anchors.horizontalCenter: parent.horizontalCenter
                            visible: !root.wallpaperSwitcherOpen
                            vertical: true
                            floatingMode: theme.floatingMode
                            caffeineActive: root.caffeineActive
                            stashCount: stashActivityModel.count
                            background: theme.bg
                            updateStatus: updater
                            showCaffeine: !screenWrapper.isWorkspaceEmpty
                            worldClockActive: root.worldClockScreen === screenWrapper.modelData.name
                            dateHovered: leftDateMouse.containsMouse || leftPinMouse.containsMouse
                            fontFamily: root.barFont
                            accent: theme.accent
                            hoverColor: theme.fg
                            tooltip: leftTooltip
                            onActivated: (indicator, button) => root.activateCenterIndicator(indicator, button, screenWrapper.modelData, leftWin, true)
                        }

                        // Center pin (Empty workspace mode): time-only vertical pin (22x44)
                        Rectangle {
                            id: leftCenterTimePin
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.verticalCenterOffset: (leftBarBody.pinIndicatorsExtent - leftBarBody.weatherExtent) / 2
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
                                anchors.top: parent.top
                                anchors.topMargin: 4
                                anchors.horizontalCenter: parent.horizontalCenter
                                spacing: 0

                                Repeater {
                                    model: [root.format12Hour(sysClock.date), root.pad2(sysClock.date.getMinutes()), root.formatAmPm(sysClock.date)]

                                    delegate: Item {
                                        required property string modelData
                                        width: 22
                                        height: 12

                                        Text {
                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 110
                                                }
                                            }
                                            anchors.centerIn: parent
                                            anchors.verticalCenterOffset: 1
                                            text: modelData
                                            color: leftPinMouse.containsMouse ? screenWrapper.activeHoverTextColor : theme.bg
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }
                            }

                            MouseArea {
                                id: leftPinMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: leftTooltip.showFor(leftCenterTimePin, "System Monitor", "")
                                onExited: leftTooltip.hideFor(leftCenterTimePin)
                                onClicked: root.togglePopup("sysmon_popup", "close", "QS_CENTER_PIN=1")
                            }
                        }

                        WeatherLabel {
                            id: leftWeather
                            anchors.top: screenWrapper.isWorkspaceEmpty ? leftCenterTimePin.bottom : leftCenterDate.bottom
                            anchors.horizontalCenter: parent.horizontalCenter
                            feed: weather
                            tooltip: leftTooltip
                            foreground: theme.fg
                            accent: theme.accent
                            fontFamily: root.barFont
                            fontPointSize: root.barFontPointSize
                            vertical: true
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

                            // Expandable system tray icons inside bar (above tray count toggle)
                            Column {
                                id: leftSysTrayDrawer

                                HoverHandler {
                                    onHoveredChanged: {
                                        root.hoveredDrawerCount = Math.max(0, root.hoveredDrawerCount + (hovered ? 1 : -1));
                                        root.refreshDrawerAutoCollapse();
                                    }
                                }

                                width: 22
                                spacing: 2
                                height: root.visibleTrayItems.length > 0 ? implicitHeight : 0
                                opacity: root.visibleTrayItems.length > 0 ? 1 : 0
                                visible: root.visibleTrayItems.length > 0 || height > 0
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
                                    model: root.visibleTrayItems

                                    delegate: Item {
                                        id: leftSysTrayItem
                                        required property var modelData
                                        readonly property bool isMenuActive: trayOptionsPopup.isOpen && trayOptionsPopup.trayItem === modelData
                                        width: 22
                                        height: 18

                                        Rectangle {
                                            visible: leftSysTrayItem.isMenuActive
                                            anchors.left: parent.left
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: 2
                                            height: 12
                                            color: theme.accent
                                        }

                                        TrayIcon {
                                            anchors.centerIn: parent
                                            width: 11
                                            height: 11
                                            trayItem: modelData
                                            accent: theme.accent
                                            opacity: (leftSysTrayMouse.containsMouse || leftSysTrayItem.isMenuActive) ? 1.0 : 0.85

                                            Behavior on opacity {
                                                NumberAnimation {
                                                    duration: 110
                                                }
                                            }
                                        }

                                        MouseArea {
                                            id: leftSysTrayMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                                            onEntered: {
                                                var title = String(modelData.tooltipTitle || modelData.title || modelData.id || "Tray App");
                                                var hint = root.trayClickHint(modelData);
                                                leftTooltip.showFor(leftSysTrayItem, title, hint);
                                            }
                                            onExited: leftTooltip.hideFor(leftSysTrayItem)
                                            onClicked: mouse => {
                                                var posY = Math.round(leftSysTrayItem.mapToItem(leftBarBody, 0, leftSysTrayItem.height / 2).y);
                                                root.handleSysTrayClick(screenWrapper.modelData, modelData, mouse.button, posY);
                                            }
                                        }
                                    }
                                }
                            }

                            // custom/tray_toggle (upright, padding: 4px 0)
                            Item {
                                id: leftTrayCountItem
                                visible: root.trayCount > 0
                                width: 22
                                height: visible ? 19 : 0

                                TrayArrow {
                                    anchors.centerIn: parent
                                    expanded: root.sysTrayExpanded
                                    vertical: true
                                    animEnabled: root.barAnimEnabled
                                    ink: (leftTrayCountMouse.containsMouse || root.sysTrayExpanded) ? theme.fg : theme.accent
                                }

                                MouseArea {
                                    id: leftTrayCountMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: leftTooltip.showFor(leftTrayCountItem, root.sysTrayExpanded ? "Hide System Tray" : ("System Tray (" + root.trayCount + ")"), "")
                                    onExited: leftTooltip.hideFor(leftTrayCountItem)
                                    onClicked: {
                                        root.sysTrayExpanded = !root.sysTrayExpanded;
                                        if (!root.sysTrayExpanded)
                                            trayOptionsPopup.closePopup();
                                        leftTooltip.showFor(leftTrayCountItem, root.sysTrayExpanded ? "Hide System Tray" : ("System Tray (" + root.trayCount + ")"), "");
                                    }
                                }
                            }

                            // VPN status
                            Item {
                                id: leftVpnBox
                                width: 22
                                height: 22

                                VpnIcon {
                                    anchors.centerIn: parent
                                    warp: root.warpConnected
                                    connected: root.vpnConnected
                                    accent: leftVpnMouse.containsMouse ? theme.fg : theme.accent
                                }

                                MouseArea {
                                    id: leftVpnMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: leftTooltip.showFor(leftVpnBox, root.vpnTooltip, "")
                                    onExited: leftTooltip.hideFor(leftVpnBox)
                                    onClicked: root.togglePopup("tailscale_popup", "close", root.warpConnected ? "QS_WARP_ACTIVE=1" : "")
                                }
                            }

                            // network (rotate 270, padding: 4px 0)
                            Item {
                                id: leftNetworkBox
                                width: 22
                                height: Math.ceil(leftNetworkText.implicitWidth) + 7

                                Text {
                                    id: leftNetworkText
                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 110
                                        }
                                    }
                                    anchors.centerIn: parent
                                    rotation: 90
                                    text: root.networkText()
                                    color: leftNetworkMouse.containsMouse ? theme.fg : theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: leftNetworkMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: leftTooltip.showFor(leftNetworkBox, root.networkTooltipName(), "SUPER+ALT+W")
                                    onExited: leftTooltip.hideFor(leftNetworkBox)
                                    onClicked: root.togglePopup("network_popup", "close")
                                }
                            }

                            // pulseaudio (rotate 270, padding: 4px 0)
                            Item {
                                id: leftAudioBox
                                readonly property string pctText: root.audioPercentText()
                                readonly property color textColor: root.isAudioOverdrive() ? theme.error : (leftAudioMouse.containsMouse ? theme.fg : theme.accent)
                                width: 22
                                height: Math.ceil(leftAudioCol.implicitHeight) + 7

                                Column {
                                    id: leftAudioCol
                                    anchors.centerIn: parent
                                    spacing: (root.mediaPlaying && root.mediaArtUrl !== "") ? 5 : 3

                                    Item {
                                        visible: leftAudioBox.pctText !== ""
                                        width: 22
                                        height: visible ? Math.ceil(leftAudioPctText.implicitWidth) : 0

                                        Text {
                                            id: leftAudioPctText
                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 110
                                                }
                                            }
                                            anchors.centerIn: parent
                                            rotation: 90
                                            text: leftAudioBox.pctText
                                            color: leftAudioBox.textColor
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    Loader {
                                        readonly property bool hasArt: root.mediaPlaying && root.mediaArtUrl !== ""
                                        width: 22
                                        height: hasArt ? 12 : 0
                                        opacity: hasArt ? 1 : 0
                                        visible: height > 0
                                        clip: true
                                        sourceComponent: mediaArtCircleComp

                                        Behavior on height {
                                            enabled: root.barAnimEnabled
                                            NumberAnimation {
                                                duration: 180
                                                easing.type: Easing.InOutCubic
                                            }
                                        }

                                        Behavior on opacity {
                                            enabled: root.barAnimEnabled
                                            NumberAnimation {
                                                duration: 150
                                                easing.type: Easing.InOutCubic
                                            }
                                        }
                                    }

                                    Item {
                                        width: 22
                                        height: Math.ceil(leftAudioIconText.implicitWidth)

                                        Text {
                                            id: leftAudioIconText
                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 110
                                                }
                                            }
                                            anchors.centerIn: parent
                                            rotation: 90
                                            text: root.audioIconText()
                                            color: leftAudioBox.textColor
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize + 2.0
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }

                                MouseArea {
                                    id: leftAudioMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: leftTooltip.showFor(leftAudioBox, root.audioTooltipName(), "SUPER+SHIFT+M")
                                    onExited: leftTooltip.hideFor(leftAudioBox)
                                    onClicked: mouse => {
                                        if ((mouse.button === Qt.RightButton || mouse.button === Qt.MiddleButton) && root.mediaPlaying)
                                            root.toggleMediaPlayPause();
                                        else
                                            root.togglePopup("volume_popup", "close");
                                    }
                                    onWheel: wheel => {
                                        if (wheel.angleDelta.y > 0)
                                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "volume", "up"]);
                                        else if (wheel.angleDelta.y < 0)
                                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "volume", "down"]);
                                    }
                                }
                            }

                            // library (rotate 270)
                            Item {
                                id: leftLibraryBox
                                width: 22
                                height: Math.ceil(leftLibraryText.implicitWidth) + 7

                                Text {
                                    id: leftLibraryText
                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 110
                                        }
                                    }
                                    anchors.centerIn: parent
                                    rotation: 90
                                    text: "Library"
                                    color: leftLibraryMouse.containsMouse ? theme.fg : theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: leftLibraryMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: leftTooltip.showFor(leftLibraryBox, "Library", "SUPER+SHIFT+R")
                                    onExited: leftTooltip.hideFor(leftLibraryBox)
                                    onClicked: root.toggleLibrary(screenWrapper.modelData?.name || "")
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
                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 110
                                        }
                                    }
                                    anchors.centerIn: parent
                                    rotation: 90
                                    text: root.batteryText()
                                    color: leftBatteryMouse.containsMouse ? theme.fg : theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: leftBatteryMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: leftTooltip.showFor(leftBatteryBox, root.batteryTooltipName(), "SUPER+SHIFT+P")
                                    onExited: leftTooltip.hideFor(leftBatteryBox)
                                    onClicked: root.togglePopup("battery_popup", "close")
                                }
                            }

                            // clock (padding: 4px 0, 3 lines * 12px + 8px = 44px)
                            Rectangle {
                                id: leftClockBox
                                width: 22
                                height: 44
                                color: screenWrapper.activeHighlightColor

                                Column {
                                    anchors.centerIn: parent
                                    spacing: 0

                                    Repeater {
                                        model: [root.format12Hour(sysClock.date), root.pad2(sysClock.date.getMinutes()), root.formatAmPm(sysClock.date)]

                                        delegate: Item {
                                            required property string modelData
                                            width: 22
                                            height: 12

                                            Text {
                                                Behavior on color {
                                                    ColorAnimation {
                                                        duration: 110
                                                    }
                                                }
                                                anchors.centerIn: parent
                                                anchors.verticalCenterOffset: 1
                                                text: modelData
                                                color: leftClockMouse.containsMouse ? screenWrapper.activeHoverTextColor : theme.bg
                                                font.family: root.barFont
                                                font.pointSize: root.barFontPointSize
                                                font.hintingPreference: Font.PreferVerticalHinting
                                                renderType: Text.NativeRendering
                                            }
                                        }
                                    }
                                }

                                MouseArea {
                                    id: leftClockMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: leftTooltip.showFor(leftClockBox, "System Monitor", "")
                                    onExited: leftTooltip.hideFor(leftClockBox)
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
                    visible: (root.isVisible || screenWrapper.authorizing) && theme.floatingMode
                    onVisibleChanged: {
                        if (!visible)
                            topTooltip.clearNow();
                    }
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
                        readonly property int pinIndicatorsExtent: root.wallpaperSwitcherOpen ? 0 : topCenterIndicators.activeExtent
                        readonly property int weatherExtent: weather.available ? topWeather.implicitWidth : 0

                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: screenWrapper.isWorkspaceEmpty ? pinWidth + pinIndicatorsExtent + weatherExtent : topWin.width
                        color: screenWrapper.barBgColor
                        clip: true

                        Behavior on color {
                            enabled: root.barAnimEnabled
                            ColorAnimation {
                                duration: 180
                                easing.type: Easing.InOutCubic
                            }
                        }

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

                        // Left section: Workspaces and Window Title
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
                                id: topWorkspaces
                                height: 20
                                spacing: 0

                                Repeater {
                                    model: screenWrapper.workspacesList

                                    delegate: Rectangle {
                                        id: topWsItem
                                        required property var modelData
                                        readonly property bool isActive: modelData.id === screenWrapper.activeWsId

                                        width: Math.max(17, Math.ceil(topWsText.implicitWidth) + 2)
                                        height: 20
                                        color: isActive ? screenWrapper.activeHighlightColor : "transparent"

                                        Text {
                                            id: topWsText
                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 110
                                                }
                                            }
                                            anchors.centerIn: parent
                                            anchors.verticalCenterOffset: 1
                                            text: root.toRoman(modelData.id)
                                            color: isActive ? (topWsMouse.containsMouse ? screenWrapper.activeHoverTextColor : theme.bg) : (topWsMouse.containsMouse ? theme.accent : theme.fg_light)
                                            font.family: root.barFont
                                            font.pointSize: root.barFontPointSize
                                            font.hintingPreference: Font.PreferVerticalHinting
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            id: topWsMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onEntered: topTooltip.showFor(topWsItem, "Workspace " + root.toRoman(modelData.id), "SUPER+" + (modelData.id % 10))
                                            onExited: topTooltip.hideFor(topWsItem)
                                            onClicked: {
                                                topTooltip.clearNow();
                                                Hyprland.dispatch("hl.dsp.focus({ workspace = " + modelData.id + " })");
                                            }
                                        }
                                    }
                                }
                            }

                            // hyprland/window (padding: 0 4px)
                            Item {
                                id: topWindowBox
                                readonly property string titleStr: root.truncatedTitle(60)
                                visible: titleStr.length > 0 && width > 0
                                width: Math.max(0, Math.min(Math.ceil(topWindowText.implicitWidth) + 8, topCenterIndicators.x + topCenterIndicators.width - topCenterIndicators.shownExtent - topLeftModules.x - topWorkspaces.width - 2 * topLeftModules.spacing))
                                height: 20

                                Text {
                                    id: topWindowText
                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 110
                                        }
                                    }
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    width: Math.max(0, parent.width - 8)
                                    elide: Text.ElideRight
                                    horizontalAlignment: Text.AlignHCenter
                                    text: parent.titleStr
                                    color: topWindowMouse.containsMouse ? theme.fg : theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: topWindowMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: topTooltip.showFor(topWindowBox, "Workspaces", "SUPER+SPACE")
                                    onExited: topTooltip.hideFor(topWindowBox)
                                    onClicked: root.togglePopup("workspace_popup", "close")
                                }
                            }
                        }

                        // Center section (Full mode): clock#date (padding: 0 6px)
                        Rectangle {
                            id: topDateBox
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
                                Behavior on color {
                                    ColorAnimation {
                                        duration: 110
                                    }
                                }
                                anchors.centerIn: parent
                                anchors.verticalCenterOffset: 1
                                text: root.pad2(sysClock.date.getDate()) + "/" + root.pad2(sysClock.date.getMonth() + 1) + "/" + root.pad2(sysClock.date.getFullYear() % 100)
                                color: topDateMouse.containsMouse ? screenWrapper.activeHoverTextColor : theme.bg
                                font.family: root.barFont
                                font.pointSize: root.barFontPointSize
                                font.hintingPreference: Font.PreferVerticalHinting
                                renderType: Text.NativeRendering
                            }

                            MouseArea {
                                id: topDateMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: topTooltip.showFor(topDateBox, "Notifications", "SUPER+SHIFT+N")
                                onExited: topTooltip.hideFor(topDateBox)
                                onClicked: root.togglePopup("notif_popup", "toggle")
                            }
                        }

                        CenterIndicators {
                            id: topCenterIndicators
                            anchors.right: screenWrapper.isWorkspaceEmpty ? topCenterTimePin.left : topDateBox.left
                            anchors.verticalCenter: parent.verticalCenter
                            visible: !root.wallpaperSwitcherOpen
                            vertical: false
                            floatingMode: theme.floatingMode
                            caffeineActive: root.caffeineActive
                            stashCount: stashActivityModel.count
                            background: theme.bg
                            updateStatus: updater
                            showCaffeine: !screenWrapper.isWorkspaceEmpty
                            worldClockActive: root.worldClockScreen === screenWrapper.modelData.name
                            dateHovered: topDateMouse.containsMouse || topPinMouse.containsMouse
                            fontFamily: root.barFont
                            accent: theme.accent
                            hoverColor: theme.fg
                            tooltip: topTooltip
                            onActivated: (indicator, button) => root.activateCenterIndicator(indicator, button, screenWrapper.modelData, topWin, false)
                        }

                        // Center pin (Empty workspace mode): time-only horizontal pill
                        Rectangle {
                            id: topCenterTimePin
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.horizontalCenterOffset: (topBarBody.pinIndicatorsExtent - topBarBody.weatherExtent) / 2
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
                                Behavior on color {
                                    ColorAnimation {
                                        duration: 110
                                    }
                                }
                                anchors.centerIn: parent
                                anchors.verticalCenterOffset: 1
                                text: root.format12Hour(sysClock.date) + ":" + root.pad2(sysClock.date.getMinutes()) + " " + root.formatAmPm(sysClock.date)
                                color: topPinMouse.containsMouse ? screenWrapper.activeHoverTextColor : theme.bg
                                font.family: root.barFont
                                font.pointSize: root.barFontPointSize
                                font.hintingPreference: Font.PreferVerticalHinting
                                renderType: Text.NativeRendering
                            }

                            MouseArea {
                                id: topPinMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: topTooltip.showFor(topCenterTimePin, "System Monitor", "")
                                onExited: topTooltip.hideFor(topCenterTimePin)
                                onClicked: root.togglePopup("sysmon_popup", "close", "QS_CENTER_PIN=1")
                            }
                        }

                        WeatherLabel {
                            id: topWeather
                            anchors.left: screenWrapper.isWorkspaceEmpty ? topCenterTimePin.right : topDateBox.right
                            anchors.verticalCenter: parent.verticalCenter
                            feed: weather
                            tooltip: topTooltip
                            foreground: theme.fg
                            accent: theme.accent
                            fontFamily: root.barFont
                            fontPointSize: root.barFontPointSize
                            vertical: false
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

                            // Expandable system tray icons inside bar (beside tray count toggle)
                            Row {
                                id: topSysTrayDrawer

                                HoverHandler {
                                    onHoveredChanged: {
                                        root.hoveredDrawerCount = Math.max(0, root.hoveredDrawerCount + (hovered ? 1 : -1));
                                        root.refreshDrawerAutoCollapse();
                                    }
                                }

                                height: 20
                                spacing: 2
                                width: root.visibleTrayItems.length > 0 ? implicitWidth : 0
                                opacity: root.visibleTrayItems.length > 0 ? 1 : 0
                                visible: root.visibleTrayItems.length > 0 || width > 0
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
                                    model: root.visibleTrayItems

                                    delegate: Item {
                                        id: topSysTrayItem
                                        required property var modelData
                                        readonly property bool isMenuActive: trayOptionsPopup.isOpen && trayOptionsPopup.trayItem === modelData
                                        width: 18
                                        height: 20

                                        Rectangle {
                                            visible: topSysTrayItem.isMenuActive
                                            anchors.top: parent.top
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            width: 12
                                            height: 2
                                            color: theme.accent
                                        }

                                        TrayIcon {
                                            anchors.centerIn: parent
                                            width: 11
                                            height: 11
                                            trayItem: modelData
                                            accent: theme.accent
                                            opacity: (topSysTrayMouse.containsMouse || topSysTrayItem.isMenuActive) ? 1.0 : 0.85

                                            Behavior on opacity {
                                                NumberAnimation {
                                                    duration: 110
                                                }
                                            }
                                        }

                                        MouseArea {
                                            id: topSysTrayMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                                            onEntered: {
                                                var title = String(modelData.tooltipTitle || modelData.title || modelData.id || "Tray App");
                                                var hint = root.trayClickHint(modelData);
                                                topTooltip.showFor(topSysTrayItem, title, hint);
                                            }
                                            onExited: topTooltip.hideFor(topSysTrayItem)
                                            onClicked: mouse => {
                                                var posX = Math.round(topSysTrayItem.mapToItem(topBarBody, topSysTrayItem.width / 2, 0).x);
                                                root.handleSysTrayClick(screenWrapper.modelData, modelData, mouse.button, posX);
                                            }
                                        }
                                    }
                                }
                            }

                            // custom/tray_toggle (padding: 0 4px)
                            Item {
                                id: topTrayCountItem
                                visible: root.trayCount > 0
                                width: visible ? (topTrayArrow.implicitWidth + 6) : 0
                                height: 20

                                TrayArrow {
                                    id: topTrayArrow
                                    anchors.centerIn: parent
                                    expanded: root.sysTrayExpanded
                                    vertical: false
                                    animEnabled: root.barAnimEnabled
                                    ink: (topTrayCountMouse.containsMouse || root.sysTrayExpanded) ? theme.fg : theme.accent
                                }

                                MouseArea {
                                    id: topTrayCountMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: topTooltip.showFor(topTrayCountItem, root.sysTrayExpanded ? "Hide System Tray" : ("System Tray (" + root.trayCount + ")"), "")
                                    onExited: topTooltip.hideFor(topTrayCountItem)
                                    onClicked: {
                                        root.sysTrayExpanded = !root.sysTrayExpanded;
                                        if (!root.sysTrayExpanded)
                                            trayOptionsPopup.closePopup();
                                        topTooltip.showFor(topTrayCountItem, root.sysTrayExpanded ? "Hide System Tray" : ("System Tray (" + root.trayCount + ")"), "");
                                    }
                                }
                            }

                            // VPN status
                            Item {
                                id: topVpnBox
                                width: 22
                                height: 20

                                VpnIcon {
                                    anchors.centerIn: parent
                                    warp: root.warpConnected
                                    connected: root.vpnConnected
                                    accent: topVpnMouse.containsMouse ? theme.fg : theme.accent
                                    anchors.verticalCenterOffset: 1
                                }

                                MouseArea {
                                    id: topVpnMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: topTooltip.showFor(topVpnBox, root.vpnTooltip, "")
                                    onExited: topTooltip.hideFor(topVpnBox)
                                    onClicked: root.togglePopup("tailscale_popup", "close", root.warpConnected ? "QS_WARP_ACTIVE=1" : "")
                                }
                            }

                            // network (padding: 0 4px)
                            Item {
                                id: topNetworkBox
                                width: Math.ceil(topNetworkText.implicitWidth) + 8
                                height: 20

                                Text {
                                    id: topNetworkText
                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 110
                                        }
                                    }
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: root.networkText()
                                    color: topNetworkMouse.containsMouse ? theme.fg : theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: topNetworkMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: topTooltip.showFor(topNetworkBox, root.networkTooltipName(), "SUPER+ALT+W")
                                    onExited: topTooltip.hideFor(topNetworkBox)
                                    onClicked: root.togglePopup("network_popup", "close")
                                }
                            }

                            // pulseaudio (padding: 0 4px)
                            Item {
                                id: topAudioBox
                                readonly property string pctText: root.audioPercentText()
                                readonly property color textColor: root.isAudioOverdrive() ? theme.error : (topAudioMouse.containsMouse ? theme.fg : theme.accent)
                                width: Math.ceil(topAudioRow.implicitWidth) + 8
                                height: 20

                                Row {
                                    id: topAudioRow
                                    anchors.centerIn: parent
                                    spacing: (root.mediaPlaying && root.mediaArtUrl !== "") ? 5 : 3

                                    Text {
                                        visible: topAudioBox.pctText !== ""
                                        Behavior on color {
                                            ColorAnimation {
                                                duration: 110
                                            }
                                        }
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.verticalCenterOffset: 1
                                        text: topAudioBox.pctText
                                        color: topAudioBox.textColor
                                        font.family: root.barFont
                                        font.pointSize: root.barFontPointSize
                                        font.hintingPreference: Font.PreferVerticalHinting
                                        renderType: Text.NativeRendering
                                    }

                                    Loader {
                                        readonly property bool hasArt: root.mediaPlaying && root.mediaArtUrl !== ""
                                        width: hasArt ? 12 : 0
                                        height: 20
                                        opacity: hasArt ? 1 : 0
                                        visible: width > 0
                                        clip: true
                                        sourceComponent: mediaArtCircleComp

                                        Behavior on width {
                                            enabled: root.barAnimEnabled
                                            NumberAnimation {
                                                duration: 180
                                                easing.type: Easing.InOutCubic
                                            }
                                        }

                                        Behavior on opacity {
                                            enabled: root.barAnimEnabled
                                            NumberAnimation {
                                                duration: 150
                                                easing.type: Easing.InOutCubic
                                            }
                                        }
                                    }

                                    Text {
                                        Behavior on color {
                                            ColorAnimation {
                                                duration: 110
                                            }
                                        }
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.verticalCenterOffset: 1
                                        text: root.audioIconText()
                                        color: topAudioBox.textColor
                                        font.family: root.barFont
                                        font.pointSize: root.barFontPointSize + 2.0
                                        font.hintingPreference: Font.PreferVerticalHinting
                                        renderType: Text.NativeRendering
                                    }
                                }

                                MouseArea {
                                    id: topAudioMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: topTooltip.showFor(topAudioBox, root.audioTooltipName(), "SUPER+SHIFT+M")
                                    onExited: topTooltip.hideFor(topAudioBox)
                                    onClicked: mouse => {
                                        if ((mouse.button === Qt.RightButton || mouse.button === Qt.MiddleButton) && root.mediaPlaying)
                                            root.toggleMediaPlayPause();
                                        else
                                            root.togglePopup("volume_popup", "close");
                                    }
                                    onWheel: wheel => {
                                        if (wheel.angleDelta.y > 0)
                                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "volume", "up"]);
                                        else if (wheel.angleDelta.y < 0)
                                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "volume", "down"]);
                                    }
                                }
                            }

                            // library (padding: 0 6px)
                            Item {
                                id: topLibraryBox
                                width: Math.ceil(topLibraryText.implicitWidth) + 12
                                height: 20

                                Text {
                                    id: topLibraryText
                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 110
                                        }
                                    }
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: "Library"
                                    color: topLibraryMouse.containsMouse ? theme.fg : theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: topLibraryMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: topTooltip.showFor(topLibraryBox, "Library", "SUPER+SHIFT+R")
                                    onExited: topTooltip.hideFor(topLibraryBox)
                                    onClicked: root.toggleLibrary(screenWrapper.modelData?.name || "")
                                }
                            }

                            // battery (padding: 0 4px)
                            Item {
                                id: topBatteryBox
                                visible: root.batteryVisible()
                                width: visible ? (Math.ceil(topBatteryText.implicitWidth) + 8) : 0
                                height: 20

                                Text {
                                    id: topBatteryText
                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 110
                                        }
                                    }
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: root.batteryText()
                                    color: topBatteryMouse.containsMouse ? theme.fg : theme.accent
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: topBatteryMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: topTooltip.showFor(topBatteryBox, root.batteryTooltipName(), "SUPER+SHIFT+P")
                                    onExited: topTooltip.hideFor(topBatteryBox)
                                    onClicked: root.togglePopup("battery_popup", "close")
                                }
                            }

                            // clock (padding: 0 6px)
                            Rectangle {
                                id: topClockBox
                                width: Math.ceil(topClockText.implicitWidth) + 14
                                height: 20
                                color: screenWrapper.activeHighlightColor

                                Text {
                                    id: topClockText
                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 110
                                        }
                                    }
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 1
                                    text: root.format12Hour(sysClock.date) + ":" + root.pad2(sysClock.date.getMinutes()) + " " + root.formatAmPm(sysClock.date)
                                    color: topClockMouse.containsMouse ? screenWrapper.activeHoverTextColor : theme.bg
                                    font.family: root.barFont
                                    font.pointSize: root.barFontPointSize
                                    font.hintingPreference: Font.PreferVerticalHinting
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: topClockMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: topTooltip.showFor(topClockBox, "System Monitor", "")
                                    onExited: topTooltip.hideFor(topClockBox)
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
