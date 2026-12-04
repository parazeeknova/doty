import QtQuick
import QtQuick.Controls.Basic as Controls
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    property var activeNotifs: []
    property var historyNotifs: []
    property var clearSnapshot: null
    property var clearHistorySnapshot: []
    readonly property bool clearingNotifications: clearSnapshot !== null
    readonly property var shownActiveNotifs: clearingNotifications ? clearSnapshot : activeNotifs
    readonly property var shownHistoryNotifs: clearingNotifications ? clearHistorySnapshot : historyNotifs
    readonly property bool historyActionsEnabled: shownHistoryNotifs.length > 0 && !clearingNotifications && !historyActionProc.running
    property var clearKeys: new Set()
    property real clearProgress: 0
    property bool clearAcknowledged: false
    property bool dndEnabled: false
    property bool historyExpanded: launchPage === "history"
    property bool pendingNotifRefresh: false
    property bool btEnabled: false
    property bool wifiEnabled: false
    property bool audioMuted: false
    property bool glassEnabled: theme.glassEnabled
    property string hourStr: ""
    property string minStr: ""
    property string secStr: ""
    property string ampmStr: ""
    property string uptimeStr: ""
    property int calendarMonthOffset: 0
    // Track expanded notification IDs
    property var expandedNotifIds: ({})
    // Pomodoro properties
    property bool pomoActive: false
    // Screentime properties
    property int screentimeOffset: 0
    property string screentimeLabel: "Today"
    property string screentimeTotal: "0m"
    property string screentimeIdle: "0m"
    property var screentimeHourly: []
    property var screentimeApps: []
    property string screentimeTrend: ""
    property double pomoEndTime: 0
    property int pomoDuration: 1500
    property bool pomoPaused: false
    property int pomoPausedTimeLeft: 0
    property int lastActiveSection: 0
    property int lastActiveSubIndex: 0
    property bool isKeyboardTriggered: Quickshell.env("QS_KEYBOARD") === "1"
    property string focusScreen: Hyprland.focusedMonitor?.name ?? Quickshell.screens[0]?.name ?? ""

    signal requestClose
    signal requestOpen
    signal requestToggle
    signal focusPage(int section)
    readonly property string launchPage: Quickshell.env("QS_NOTIF_PAGE")
    readonly property var pageSections: ({
            notifications: 2,
            history: 3,
            calendar: 1,
            screentime: 0
        })

    // Warm-open mode: process stays alive after close, reopened via IPC.
    property bool stayResident: true

    function getCalendarDays(offset) {
        var date = new Date();
        date.setMonth(date.getMonth() + offset);
        var year = date.getFullYear();
        var month = date.getMonth();
        var firstDay = new Date(year, month, 1);
        var startDayOfWeek = firstDay.getDay();
        var numDays = new Date(year, month + 1, 0).getDate();
        var numDaysPrev = new Date(year, month, 0).getDate();
        var days = [];
        for (var i = startDayOfWeek - 1; i >= 0; i--) {
            days.push({
                "day": numDaysPrev - i,
                "isCurrentMonth": false,
                "isToday": false
            });
        }
        var todayDate = new Date();
        for (var d = 1; d <= numDays; d++) {
            var isToday = (todayDate.getDate() === d && todayDate.getMonth() === month && todayDate.getFullYear() === year);
            days.push({
                "day": d,
                "isCurrentMonth": true,
                "isToday": isToday
            });
        }
        var remaining = 42 - days.length;
        for (var n = 1; n <= remaining; n++) {
            days.push({
                "day": n,
                "isCurrentMonth": false,
                "isToday": false
            });
        }
        return days;
    }

    function iconExists(iconName) {
        if (!iconName)
            return false;

        var path = Quickshell.iconPath(iconName, true);
        return path && path.length > 0 && !String(path).includes("image-missing");
    }

    function iconFromString(value) {
        if (!value)
            return "";

        var name = String(value);
        var entry = DesktopEntries.byId(name);
        if (entry && entry.icon && root.iconExists(entry.icon))
            return entry.icon;

        var substitutions = {
            "code": "visual-studio-code",
            "code-url-handler": "visual-studio-code",
            "code-insiders": "visual-studio-code-insiders",
            "codium": "vscodium",
            "footclient": "foot",
            "ghostty": "com.mitchellh.ghostty",
            "google-chrome": "google-chrome",
            "kitty": "kitty",
            "org.wezfurlong.wezterm": "org.wezfurlong.wezterm",
            "steam": "steam",
            "vesktop": "vesktop",
            "wezterm": "org.wezfurlong.wezterm",
            "zen": "zen-browser"
        };
        var lower = name.toLowerCase();
        if (substitutions[name] && root.iconExists(substitutions[name]))
            return substitutions[name];

        if (substitutions[lower] && root.iconExists(substitutions[lower]))
            return substitutions[lower];

        if (root.iconExists(name))
            return name;

        if (root.iconExists(lower))
            return lower;

        var lastDomainPart = name.split(".").pop();
        if (root.iconExists(lastDomainPart))
            return lastDomainPart;

        if (root.iconExists(lastDomainPart.toLowerCase()))
            return lastDomainPart.toLowerCase();

        var kebab = lower.replace(/\s+/g, "-").replace(/_/g, "-");
        if (root.iconExists(kebab))
            return kebab;

        var heuristicEntry = DesktopEntries.heuristicLookup(name);
        if (heuristicEntry && heuristicEntry.icon && root.iconExists(heuristicEntry.icon))
            return heuristicEntry.icon;

        return "";
    }

    function refreshNotifsStatus() {
        if (checkNotifsProc.running) {
            root.pendingNotifRefresh = true;
            return;
        }
        root.pendingNotifRefresh = false;
        checkNotifsProc.running = true;
    }

    function notificationKey(notif) {
        return String(notif.key || notif.id || "");
    }

    function clearNotifications() {
        if (clearingNotifications || !activeNotifs.length || dismissBatch.running)
            return;
        clearKeys = new Set(activeNotifs.map(notificationKey).filter(Boolean));
        if (!clearKeys.size)
            return;
        clearProgress = 0;
        clearAcknowledged = false;
        // Keep the current delegates alive until the exit finishes and the store catches up.
        clearHistorySnapshot = historyNotifs;
        clearSnapshot = activeNotifs;
        const encodedKeys = encodeURIComponent(JSON.stringify(Array.from(clearKeys))).replace(/'/g, "%27");
        dismissBatch.command = ["quickshell", "-c", "notifications", "ipc", "call", "notifications", "dismissKeys", encodedKeys];
        dismissBatch.running = true;
        clearAnimation.start();
        clearTimeout.restart();
    }

    function finishClear() {
        clearTimeout.stop();
        clearAnimation.stop();
        clearSnapshot = null;
        clearHistorySnapshot = [];
        clearKeys = new Set();
        clearProgress = 0;
        clearAcknowledged = false;
    }

    function finishClearIfReady() {
        if (clearingNotifications && clearAcknowledged && clearProgress === 1 && !activeNotifs.some(notif => clearKeys.has(notificationKey(notif))))
            finishClear();
    }

    NumberAnimation {
        id: clearAnimation
        target: root
        property: "clearProgress"
        to: 1
        duration: 300
        onFinished: {
            root.finishClearIfReady();
            if (root.clearingNotifications)
                root.refreshNotifsStatus();
        }
    }

    Timer {
        id: clearTimeout
        interval: 2200
        onTriggered: {
            root.finishClear();
            root.refreshNotifsStatus();
        }
    }

    Process {
        id: dismissBatch
        stdout: StdioCollector {
            onStreamFinished: {
                if (!root.clearingNotifications)
                    return;
                if (text.trim() !== "ok") {
                    root.finishClear();
                    return;
                }
                root.clearAcknowledged = true;
                root.finishClearIfReady();
            }
        }
        onExited: (code, status) => {
            if (code !== 0 || status !== 0)
                root.finishClear();
        }
    }

    function runHistoryAction(method) {
        if (!historyActionsEnabled)
            return;
        historyActionProc.command = ["quickshell", "-c", "notifications", "ipc", "call", "notifications", method];
        historyActionProc.running = true;
    }

    Process {
        id: historyActionProc
        onExited: root.refreshNotifsStatus()
    }

    component HistoryAction: Rectangle {
        id: control

        required property string glyph
        required property string label
        required property bool keyboardFocused
        required property bool available
        property bool destructive: false
        signal clicked

        width: 18
        height: 18
        opacity: available ? 1 : 0.72
        color: control.available && (control.keyboardFocused || pointer.containsMouse) ? Qt.alpha(control.destructive ? theme.error : theme.accent, 0.16) : "transparent"
        Accessible.role: Accessible.Button
        Accessible.name: label
        Accessible.onPressAction: if (available)
            clicked()

        Behavior on opacity {
            NumberAnimation {
                duration: 140
            }
        }
        Behavior on color {
            ColorAnimation {
                duration: 140
            }
        }

        Text {
            anchors.centerIn: parent
            text: control.glyph
            color: control.available && pointer.containsMouse && control.destructive ? theme.error : theme.accent
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 10
            renderType: Text.NativeRendering
            Behavior on color {
                ColorAnimation {
                    duration: 140
                }
            }
        }

        MouseArea {
            id: pointer
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: control.available ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: {
                if (control.available)
                    control.clicked();
            }
        }

        Controls.ToolTip {
            visible: pointer.containsMouse
            text: control.label
            delay: 400
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 9
            contentItem: Text {
                text: control.label
                color: theme.accent
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 9
            }
            background: Rectangle {
                color: theme.popupBgColor
                border.color: theme.accent
            }
        }
    }

    function toggleNotifExpand(expandKey) {
        var copy = Object.assign({}, root.expandedNotifIds);
        copy[expandKey] = !copy[expandKey];
        root.expandedNotifIds = copy;
    }

    function triggerRefresh() {
        refreshNotifsStatus();
        checkScreentimeProc.running = false;
        checkScreentimeProc.launchedOffset = root.screentimeOffset;
        checkScreentimeProc.command = [root.homeDir + "/.local/bin/get_screentime_status", String(root.screentimeOffset)];
        checkScreentimeProc.running = true;
        focusStateFile.reload();
        notifQuietFile.reload();
        notifLiveFile.reload();
        notifHistoryFile.reload();
    }

    function savePomoState() {
        var state = {
            "active": root.pomoActive,
            "endTime": root.pomoEndTime,
            "duration": root.pomoDuration,
            "paused": root.pomoPaused,
            "pausedTimeLeft": root.pomoPausedTimeLeft
        };
        var stateStr = JSON.stringify(state);
        savePomoProc.command = ["sh", "-c", "echo '" + stateStr + "' > /tmp/quickshell_pomodoro.json"];
        savePomoProc.running = false;
        savePomoProc.running = true;
    }

    function formatPomoTime(secs) {
        var m = Math.floor(secs / 60);
        var s = secs % 60;
        return (m < 10 ? "0" + m : m) + ":" + (s < 10 ? "0" + s : s);
    }

    function saveFocusState(sec, sub) {
        var state = {
            "activeSection": sec,
            "activeSubIndex": sub
        };
        var stateStr = JSON.stringify(state);
        saveFocusProc.command = ["sh", "-c", "mkdir -p " + root.homeDir + "/.cache && echo '" + stateStr + "' > " + root.homeDir + "/.cache/quickshell_notif_focus.json"];
        saveFocusProc.running = false;
        saveFocusProc.running = true;
    }

    onScreentimeOffsetChanged: {
        checkScreentimeProc.running = false;
        checkScreentimeProc.launchedOffset = root.screentimeOffset;
        checkScreentimeProc.command = [root.homeDir + "/.local/bin/get_screentime_status", String(root.screentimeOffset)];
        checkScreentimeProc.running = true;
    }
    Component.onCompleted: {
        triggerRefresh();
    }

    Theme {
        id: theme
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        // Warm open: the window already exists, just re-show it. Jumps
        // straight to visible (no re-parse of the whole QML tree).
        function open() {
            root.selectInput(false);
            root.requestOpen();
        }

        function toggle() {
            root.selectInput(false);
            root.requestToggle();
        }

        function toggleKeyboard() {
            root.selectInput(true);
            root.requestToggle();
        }

        function openPage(page: string): void {
            const section = root.pageSections[page];
            if (section === undefined)
                return;
            root.selectInput(true);
            root.requestOpen();
            root.historyExpanded = page === "history";
            root.focusPage(section);
        }

        function toggleHistory() {
            root.historyExpanded = !root.historyExpanded;
        }

        target: "notif_popup"
    }

    function selectInput(keyboard: bool): void {
        root.isKeyboardTriggered = keyboard;
        root.focusScreen = Hyprland.focusedMonitor?.name ?? Quickshell.screens[0]?.name ?? "";
    }

    Timer {
        id: clockTimer

        interval: 500
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            var date = new Date();
            var hours = date.getHours();
            var minutes = date.getMinutes();
            var seconds = date.getSeconds();
            var ampm = hours >= 12 ? 'PM' : 'AM';
            hours = hours % 12;
            hours = hours ? hours : 12;
            root.hourStr = hours < 10 ? '0' + hours : String(hours);
            root.minStr = minutes < 10 ? '0' + minutes : String(minutes);
            root.secStr = seconds < 10 ? '0' + seconds : String(seconds);
            root.ampmStr = ampm;
        }
    }

    Timer {
        id: periodicRefreshTimer

        interval: 600000 // 10 minutes in ms
        repeat: true
        running: true
        onTriggered: {
            root.triggerRefresh();
        }
    }

    FileView {
        id: notifQuietFile
        path: "file://" + root.homeDir + "/.local/state/doty/notifications/quiet.json"
        watchChanges: true
        onLoaded: {
            try {
                var txt = notifQuietFile.text().trim();
                if (txt) {
                    var parsed = JSON.parse(txt);
                    root.dndEnabled = parsed.dnd === true;
                }
            } catch (e) {}
        }
        onFileChanged: reload()
    }

    FileView {
        id: notifLiveFile
        path: "file://" + root.homeDir + "/.local/state/doty/notifications/live.json"
        watchChanges: true
        onLoaded: root.refreshNotifsStatus()
        onFileChanged: reload()
    }

    FileView {
        id: notifHistoryFile
        path: "file://" + root.homeDir + "/.local/state/doty/notifications/history.json"
        watchChanges: true
        onLoaded: root.refreshNotifsStatus()
        onFileChanged: reload()
    }

    // Process to fetch notification lists
    Process {
        id: checkNotifsProc

        command: [root.homeDir + "/.config/quickshell/notif_popup/get_notif_status"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                var raw = this.text.trim();
                if (!raw)
                    return;
                try {
                    var data = JSON.parse(raw);
                    root.activeNotifs = data.active || [];
                    root.historyNotifs = data.history || [];
                    root.finishClearIfReady();
                    root.btEnabled = data.bt_enabled || false;
                    root.wifiEnabled = data.wifi_enabled || false;
                    root.audioMuted = data.audio_muted || false;
                    root.uptimeStr = data.uptime || "";
                } catch (e) {
                    console.log("Failed to parse notifications: " + e);
                }
            }
        }
        onExited: {
            if (root.pendingNotifRefresh) {
                root.pendingNotifRefresh = false;
                checkNotifsProc.running = true;
            }
        }
    }

    Process {
        id: checkScreentimeProc

        property int launchedOffset: 0

        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                // Ignore stale results from old processes
                if (checkScreentimeProc.launchedOffset !== root.screentimeOffset)
                    return;

                try {
                    var data = JSON.parse(this.text);
                    root.screentimeLabel = data.label || "";
                    root.screentimeTotal = data.total_active_time || "0m";
                    root.screentimeIdle = data.idle_time || "0m";
                    root.screentimeHourly = data.hourly_chart || [];
                    root.screentimeApps = data.top_apps || [];
                    root.screentimeTrend = data.trend_label || "";
                } catch (e) {
                    console.log("Failed to parse screentime: " + e);
                }
            }
        }
    }

    Process {
        id: checkDaemonsProc

        command: [root.homeDir + "/.local/bin/check_daemons"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                // Daemon watchdog runs silently - notifications are sent by the binary itself
                console.log("Daemon watchdog check completed");
            }
        }
    }

    FileView {
        id: pomoStateFile

        path: "file:///tmp/quickshell_pomodoro.json"
        watchChanges: true
        onLoaded: {
            try {
                var raw = pomoStateFile.text().trim();
                if (raw === "")
                    return;

                var parsed = JSON.parse(raw);
                root.pomoActive = parsed.active ?? false;
                root.pomoEndTime = parsed.endTime ?? 0;
                root.pomoDuration = parsed.duration ?? 1500;
                root.pomoPaused = parsed.paused ?? false;
                root.pomoPausedTimeLeft = parsed.pausedTimeLeft ?? 0;
                if (root.pomoActive) {
                    if (root.pomoPaused)
                        root.pomoTimeLeft = root.pomoPausedTimeLeft;
                    else
                        root.pomoTimeLeft = Math.max(0, Math.round((root.pomoEndTime - Date.now()) / 1000));
                } else {
                    root.pomoTimeLeft = 0;
                }
            } catch (e) {
                console.log("Failed to parse pomodoro state: " + e);
            }
        }
        onFileChanged: reload()
    }

    Timer {
        id: pomoLocalTimer

        interval: 1000
        repeat: true
        running: root.pomoActive && !root.pomoPaused
        onTriggered: {
            var diff = Math.max(0, Math.round((root.pomoEndTime - Date.now()) / 1000));
            root.pomoTimeLeft = diff;
            if (diff <= 0) {
                root.pomoActive = false;
                root.pomoTimeLeft = 0;
            }
        }
    }

    Process {
        id: savePomoProc

        running: false
    }

    Process {
        id: saveFocusProc

        running: false
    }

    FileView {
        id: focusStateFile

        path: "file://" + root.homeDir + "/.cache/quickshell_notif_focus.json"
        watchChanges: false
        onLoaded: {
            try {
                var raw = focusStateFile.text().trim();
                if (raw === "")
                    return;

                var parsed = JSON.parse(raw);
                if (parsed.activeSection !== undefined)
                    root.lastActiveSection = parsed.activeSection;

                if (parsed.activeSubIndex !== undefined)
                    root.lastActiveSubIndex = parsed.activeSubIndex;
            } catch (e) {
                console.log("Failed to parse focus state: " + e);
            }
        }
    }

    HyprlandFocusGrab {
        active: panels.instances.some(window => window.visible && !window.isClosing)
        windows: panels.instances
        onCleared: root.requestClose()
    }

    Variants {
        id: panels
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top
                WlrLayershell.keyboardFocus: win.visible && !win.isClosing && win.screen?.name === root.focusScreen ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: 240
                readonly property int cardHeight: mainLayout.implicitHeight + 20
                property real animSlideX: -240
                property real animSlideY: -400
                property real animProgress: 0
                property real animOpacity: 0
                property int activeSection: root.pageSections[root.launchPage] ?? root.lastActiveSection
                property int activeSubIndex: root.launchPage ? 0 : root.lastActiveSubIndex
                property bool isLoaded: false
                property bool showFocusHighlight: root.isKeyboardTriggered
                property string focusHighlightColor: showFocusHighlight ? "#30d5c4a1" : "transparent"

                function navigateSubIndex(dir) {
                    var maxItems = 0;
                    if (win.activeSection === 0)
                        maxItems = 3;
                    else if (win.activeSection === 1)
                        maxItems = 2;
                    else if (win.activeSection === 2)
                        maxItems = 1 + root.shownActiveNotifs.length;
                    else if (win.activeSection === 3)
                        maxItems = root.shownHistoryNotifs.length > 0 ? 3 : 1;
                    else if (win.activeSection === 4)
                        maxItems = 12;
                    else if (win.activeSection === 5)
                        maxItems = root.pomoActive ? 2 : 6;
                    if (maxItems > 0)
                        win.activeSubIndex = (win.activeSubIndex + dir + maxItems) % maxItems;
                    else
                        win.activeSubIndex = 0;
                }

                function triggerActiveElement() {
                    if (win.activeSection === 0) {
                        if (win.activeSubIndex === 0) {
                            root.screentimeOffset -= 1;
                        } else if (win.activeSubIndex === 1) {
                            if (root.screentimeOffset !== 0)
                                root.screentimeOffset += 1;
                        } else if (win.activeSubIndex === 2) {
                            root.triggerRefresh();
                        }
                    } else if (win.activeSection === 1) {
                        if (win.activeSubIndex === 0)
                            root.calendarMonthOffset -= 1;
                        else if (win.activeSubIndex === 1)
                            root.calendarMonthOffset += 1;
                    } else if (win.activeSection === 2) {
                        if (root.clearingNotifications)
                            return;
                        if (win.activeSubIndex === 0) {
                            root.clearNotifications();
                        } else {
                            var idx = win.activeSubIndex - 1;
                            if (idx >= 0 && idx < root.activeNotifs.length) {
                                var notif = root.activeNotifs[idx];
                                Quickshell.execDetached(["quickshell", "-c", "notifications", "ipc", "call", "notifications", "dismissId", String(notif.key || notif.id)]);
                                root.triggerRefresh();
                            }
                        }
                    } else if (win.activeSection === 3) {
                        if (win.activeSubIndex === 0) {
                            root.historyExpanded = !root.historyExpanded;
                        } else if (win.activeSubIndex === 1) {
                            root.runHistoryAction("restoreLast");
                        } else if (win.activeSubIndex === 2) {
                            root.runHistoryAction("clearHistory");
                        }
                    } else if (win.activeSection === 4) {
                        if (win.activeSubIndex === 0) {
                            Quickshell.execDetached(["quickshell", "--config", "volume_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 1) {
                            Quickshell.execDetached(["quickshell", "--config", "network_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 2) {
                            Quickshell.execDetached(["quickshell", "--config", "bluetooth_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 3) {
                            Quickshell.execDetached(["quickshell", "--config", "brightness_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 4) {
                            Quickshell.execDetached(["quickshell", "--config", "battery_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 5) {
                            Quickshell.execDetached(["quickshell", "--config", "sysmon_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 6) {
                            Quickshell.execDetached(["quickshell", "--config", "podman_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 7) {
                            Quickshell.execDetached(["quickshell", "--config", "emoji_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 8) {
                            Quickshell.execDetached(["quickshell", "--config", "media_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 9) {
                            Quickshell.execDetached(["quickshell", "--config", "vm_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 10) {
                            Quickshell.execDetached(["quickshell", "--config", "colorscheme_popup"]);
                            win.closePopup();
                        } else if (win.activeSubIndex === 11) {
                            Quickshell.execDetached(["quickshell", "--config", "wallpaper_switcher"]);
                            win.closePopup();
                        }
                    } else if (win.activeSection === 5) {
                        if (!root.pomoActive) {
                            if (win.activeSubIndex === 0) {
                                var val = parseInt(pomoInput.text);
                                if (!isNaN(val) && val > 0)
                                    root.pomoDuration = val * 60;

                                root.pomoActive = true;
                                root.pomoPaused = false;
                                root.pomoEndTime = Date.now() + root.pomoDuration * 1000;
                                root.pomoTimeLeft = root.pomoDuration;
                                root.savePomoState();
                            } else if (win.activeSubIndex === 1) {
                                root.pomoDuration = 5 * 60;
                            } else if (win.activeSubIndex === 2) {
                                root.pomoDuration = 10 * 60;
                            } else if (win.activeSubIndex === 3) {
                                root.pomoDuration = 25 * 60;
                            } else if (win.activeSubIndex === 4) {
                                root.pomoDuration = 50 * 60;
                            } else if (win.activeSubIndex === 5) {
                                var val = parseInt(pomoInput.text);
                                if (!isNaN(val) && val > 0)
                                    root.pomoDuration = val * 60;

                                root.pomoActive = true;
                                root.pomoPaused = false;
                                root.pomoEndTime = Date.now() + root.pomoDuration * 1000;
                                root.pomoTimeLeft = root.pomoDuration;
                                root.savePomoState();
                            }
                        } else {
                            if (win.activeSubIndex === 0) {
                                if (root.pomoPaused) {
                                    root.pomoPaused = false;
                                    root.pomoEndTime = Date.now() + root.pomoPausedTimeLeft * 1000;
                                    root.pomoTimeLeft = root.pomoPausedTimeLeft;
                                } else {
                                    root.pomoPaused = true;
                                    root.pomoPausedTimeLeft = root.pomoTimeLeft;
                                }
                                root.savePomoState();
                            } else if (win.activeSubIndex === 1) {
                                root.pomoActive = false;
                                root.pomoPaused = false;
                                root.pomoTimeLeft = 0;
                                root.pomoEndTime = 0;
                                root.savePomoState();
                            }
                        }
                    }
                }

                function closePopup() {
                    if (isClosing)
                        return;

                    isClosing = true;
                    introAnim.stop();
                    exitAnim.start();
                }

                onActiveSectionChanged: {
                    if (isLoaded)
                        root.saveFocusState(activeSection, activeSubIndex);
                }
                onActiveSubIndexChanged: {
                    if (isLoaded)
                        root.saveFocusState(activeSection, activeSubIndex);
                }
                screen: modelData
                color: "transparent"
                Component.onCompleted: {
                    isLoaded = true;
                    win.animSlideX = -win.cardWidth;
                    win.animSlideY = -Math.max(120, win.cardHeight);
                    introAnim.start();
                }
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: true
                implicitWidth: cardWidth + 1
                implicitHeight: theme.floatingMode ? (cardHeight + 1) : (cardHeight + 2 * endStub)

                Connections {
                    function onRequestClose() {
                        win.closePopup();
                    }

                    function onRequestOpen() {
                        exitAnim.stop();
                        win.isClosing = false;
                        win.animSlideX = -win.cardWidth;
                        win.animSlideY = -Math.max(120, win.cardHeight);
                        win.animProgress = 0;
                        win.animOpacity = 0;
                        win.visible = true;
                        introAnim.restart();
                        if (win.screen?.name === root.focusScreen)
                            popupBg.forceActiveFocus();
                        root.triggerRefresh();
                    }

                    function onFocusPage(section) {
                        win.activeSection = section;
                        win.activeSubIndex = 0;
                    }

                    function onRequestToggle() {
                        if (win.visible && !win.isClosing)
                            win.closePopup();
                        else
                            onRequestOpen();
                    }

                    target: root
                }

                anchors {
                    left: true
                    top: true
                    bottom: !theme.floatingMode
                    right: theme.floatingMode
                }

                // Span full bar height in tiling mode and full bar width in floating mode.
                margins {
                    top: theme.floatingMode ? 19 : 2
                    bottom: theme.floatingMode ? 0 : 2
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

                    // Stay resident: hide the window instead of quitting so
                    // the next open skips QML re-parse (warm open).
                    onStopped: {
                        if (root.stayResident) {
                            win.visible = false;
                            isClosing = false;
                        } else {
                            Qt.quit();
                        }
                    }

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
                        id: popupBg

                        property string hoveredButtonName: ""
                        property var hoveredButton: null

                        function updateKeyboardTooltip() {
                            if (win.activeSection === 4 && win.showFocusHighlight) {
                                tooltipHideTimer.stop();
                                if (win.activeSubIndex === 0) {
                                    popupBg.hoveredButtonName = "Volume (SUPER+SHIFT+M)";
                                    popupBg.hoveredButton = btnVol.parent;
                                } else if (win.activeSubIndex === 1) {
                                    popupBg.hoveredButtonName = "Network (SUPER+SHIFT+W)";
                                    popupBg.hoveredButton = btnNet.parent;
                                } else if (win.activeSubIndex === 2) {
                                    popupBg.hoveredButtonName = "Bluetooth (SUPER+SHIFT+F)";
                                    popupBg.hoveredButton = btnBt.parent;
                                } else if (win.activeSubIndex === 3) {
                                    popupBg.hoveredButtonName = "Brightness (SUPER+SHIFT+B)";
                                    popupBg.hoveredButton = btnBright.parent;
                                } else if (win.activeSubIndex === 4) {
                                    popupBg.hoveredButtonName = "Battery";
                                    popupBg.hoveredButton = btnBat.parent;
                                } else if (win.activeSubIndex === 5) {
                                    popupBg.hoveredButtonName = "System Monitor";
                                    popupBg.hoveredButton = btnSysmon.parent;
                                } else if (win.activeSubIndex === 6) {
                                    popupBg.hoveredButtonName = "Podman (SUPER+ALT+/)";
                                    popupBg.hoveredButton = btnPodman.parent;
                                } else if (win.activeSubIndex === 7) {
                                    popupBg.hoveredButtonName = "Emoji (SUPER+,)";
                                    popupBg.hoveredButton = btnEmoji.parent;
                                } else if (win.activeSubIndex === 8) {
                                    popupBg.hoveredButtonName = "Media (SUPER+G)";
                                    popupBg.hoveredButton = btnOcr.parent;
                                } else if (win.activeSubIndex === 9) {
                                    popupBg.hoveredButtonName = "Virtual Machine (SUPER+SHIFT+V)";
                                    popupBg.hoveredButton = btnVmm.parent;
                                } else if (win.activeSubIndex === 10) {
                                    popupBg.hoveredButtonName = "Colorscheme (SUPER+ALT+C)";
                                    popupBg.hoveredButton = btnColorscheme.parent;
                                } else if (win.activeSubIndex === 11) {
                                    popupBg.hoveredButtonName = "Wallpaper (SUPER+ALT+W)";
                                    popupBg.hoveredButton = btnWallpaper.parent;
                                }
                            } else {
                                if (popupBg.hoveredButtonName !== "" && !tooltipHideTimer.running)
                                    tooltipHideTimer.start();
                            }
                        }

                        width: parent.width + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        height: parent.height + (theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        x: theme.floatingMode ? 0 : (win.animSlideX - (barAttachment.expanded ? 1 : 0))
                        y: theme.floatingMode ? (win.animSlideY - (barAttachment.expanded ? 1 : 0)) : 0
                        opacity: win.animOpacity
                        color: theme.popupBgColor
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        antialiasing: false
                        focus: true
                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                root.requestClose();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Tab) {
                                if ((event.modifiers & Qt.ShiftModifier) || (event.modifiers & Qt.ControlModifier))
                                    win.activeSection = (win.activeSection + 5) % 6;
                                else
                                    win.activeSection = (win.activeSection + 1) % 6;
                                win.activeSubIndex = 0;
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Right) {
                                win.navigateSubIndex(1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Left) {
                                win.navigateSubIndex(-1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down) {
                                if (win.activeSection === 4) {
                                    win.navigateSubIndex(6);
                                } else if (win.activeSection === 5 && win.activeSubIndex === 0 && !root.pomoActive) {
                                    var val = parseInt(pomoInput.text);
                                    if (!isNaN(val) && val > 1) {
                                        pomoInput.text = String(val - 1);
                                        root.pomoDuration = (val - 1) * 60;
                                    }
                                } else {
                                    win.navigateSubIndex(1);
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up) {
                                if (win.activeSection === 4) {
                                    win.navigateSubIndex(-6);
                                } else if (win.activeSection === 5 && win.activeSubIndex === 0 && !root.pomoActive) {
                                    var val = parseInt(pomoInput.text);
                                    if (!isNaN(val)) {
                                        pomoInput.text = String(val + 1);
                                        root.pomoDuration = (val + 1) * 60;
                                    }
                                } else {
                                    win.navigateSubIndex(-1);
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Space) {
                                win.triggerActiveElement();
                                event.accepted = true;
                            }
                        }
                        Component.onCompleted: {
                            forceActiveFocus();
                        }

                        Connections {
                            function onActiveSectionChanged() {
                                popupBg.updateKeyboardTooltip();
                            }

                            function onActiveSubIndexChanged() {
                                popupBg.updateKeyboardTooltip();
                            }

                            function onShowFocusHighlightChanged() {
                                popupBg.updateKeyboardTooltip();
                            }

                            target: win
                        }

                        Timer {
                            id: tooltipHideTimer

                            interval: 120
                            repeat: false
                            onTriggered: {
                                popupBg.hoveredButtonName = "";
                                popupBg.hoveredButton = null;
                            }
                        }

                        Column {
                            id: mainLayout

                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.margins: 10
                            spacing: 10

                            // --- SECTION 0.1: SCREENTIME TRACKER ---
                            Column {
                                id: screentimeCol

                                function getMaxHourly(hourlyArray) {
                                    if (!hourlyArray || hourlyArray.length === 0)
                                        return 3600;

                                    var max = 0;
                                    for (var i = 0; i < hourlyArray.length; i++) {
                                        if (hourlyArray[i] > max)
                                            max = hourlyArray[i];
                                    }
                                    return max > 0 ? max : 3600;
                                }

                                width: parent.width
                                spacing: 6

                                // Header switcher + Refresh
                                Item {
                                    width: parent.width
                                    height: 16

                                    Text {
                                        text: "Screen Time"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        opacity: 0.6
                                        renderType: Text.NativeRendering
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Row {
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 12

                                        // Switcher (text-only)
                                        Row {
                                            spacing: 6
                                            anchors.verticalCenter: parent.verticalCenter

                                            Text {
                                                id: prevBtn

                                                text: "<"
                                                color: prevMouse.containsMouse ? theme.fg : theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                font.bold: true
                                                renderType: Text.NativeRendering

                                                MouseArea {
                                                    id: prevMouse

                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    onClicked: root.screentimeOffset -= 1
                                                }

                                                Rectangle {
                                                    anchors.fill: parent
                                                    color: (win.activeSection === 0 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                                    radius: 0
                                                }
                                            }

                                            Text {
                                                text: root.screentimeLabel
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                font.bold: false
                                                renderType: Text.NativeRendering
                                            }

                                            Text {
                                                id: nextBtn

                                                text: ">"
                                                color: root.screentimeOffset === 0 ? theme.fg_light : (nextMouse.containsMouse ? theme.fg : theme.accent)
                                                opacity: root.screentimeOffset === 0 ? 0.4 : 1
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                font.bold: true
                                                renderType: Text.NativeRendering

                                                MouseArea {
                                                    id: nextMouse

                                                    anchors.fill: parent
                                                    hoverEnabled: root.screentimeOffset !== 0
                                                    enabled: root.screentimeOffset !== 0
                                                    onClicked: {
                                                        if (root.screentimeOffset !== 0)
                                                            root.screentimeOffset += 1;
                                                    }
                                                }

                                                Rectangle {
                                                    anchors.fill: parent
                                                    color: (win.activeSection === 0 && win.activeSubIndex === 1) ? win.focusHighlightColor : "transparent"
                                                    radius: 0
                                                }
                                            }
                                        }

                                        // Refresh (text-only)
                                        Text {
                                            id: refreshBtn

                                            text: "Refresh"
                                            color: refreshMouse.containsMouse ? theme.fg : theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: false
                                            renderType: Text.NativeRendering
                                            anchors.verticalCenter: parent.verticalCenter

                                            MouseArea {
                                                id: refreshMouse

                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: root.triggerRefresh()
                                            }

                                            Rectangle {
                                                anchors.fill: parent
                                                color: (win.activeSection === 0 && win.activeSubIndex === 2) ? win.focusHighlightColor : "transparent"
                                                radius: 0
                                            }
                                        }
                                    }
                                }

                                // Time Labels row (active & idle - one on left, one on right)
                                Item {
                                    width: parent.width
                                    height: 22

                                    Column {
                                        anchors.left: parent.left
                                        spacing: 1

                                        Text {
                                            text: "Active"
                                            color: theme.fg_light
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 7
                                            opacity: 0.6
                                            renderType: Text.NativeRendering
                                        }

                                        Text {
                                            text: root.screentimeTotal
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 13
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    Column {
                                        anchors.right: parent.right
                                        spacing: 1

                                        Text {
                                            text: "Idle"
                                            color: theme.fg_light
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 7
                                            opacity: 0.6
                                            renderType: Text.NativeRendering
                                            anchors.right: parent.right
                                        }

                                        Text {
                                            text: root.screentimeIdle
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 13
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                            anchors.right: parent.right
                                        }
                                    }

                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        anchors.bottom: parent.bottom
                                        anchors.bottomMargin: 2
                                        text: root.screentimeTrend
                                        color: {
                                            if (text.indexOf("v") !== -1)
                                                return "#a6e3a1";

                                            // soft green for decrease
                                            if (text.indexOf("^") !== -1)
                                                return "#f38ba8";

                                            // soft red for increase
                                            return theme.fg_light;
                                        }
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        font.bold: true
                                        opacity: 0.8
                                        renderType: Text.NativeRendering
                                    }
                                }

                                // Minimal Chart with faded horizontal grid lines and timeline labels
                                Item {
                                    id: chartContainer
                                    property int maxVal: screentimeCol.getMaxHourly(root.screentimeHourly)

                                    function formatLabel(seconds) {
                                        if (seconds <= 0)
                                            return "0";

                                        var m = Math.round(seconds / 60);
                                        if (m >= 60) {
                                            var h = Math.floor(m / 60);
                                            var remM = m % 60;
                                            return remM > 0 ? h + "h " + remM + "m" : h + "h";
                                        }
                                        return m + "m";
                                    }

                                    width: parent.width
                                    height: 62

                                    // Faded Grid Lines & Labels in background
                                    Column {
                                        anchors.fill: parent
                                        anchors.bottom: parent.bottom
                                        anchors.bottomMargin: 16
                                        spacing: 16

                                        // Top Line
                                        Item {
                                            width: parent.width
                                            height: 1

                                            Rectangle {
                                                width: parent.width - 24
                                                height: 1
                                                color: theme.fg_light
                                                opacity: 0.08
                                            }

                                            Text {
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: chartContainer.formatLabel(chartContainer.maxVal)
                                                color: theme.fg_light
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 6
                                                opacity: 0.4
                                                renderType: Text.NativeRendering
                                            }
                                        }

                                        // Middle Line
                                        Item {
                                            width: parent.width
                                            height: 1

                                            Rectangle {
                                                width: parent.width - 24
                                                height: 1
                                                color: theme.fg_light
                                                opacity: 0.08
                                            }

                                            Text {
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: chartContainer.formatLabel(chartContainer.maxVal / 2)
                                                color: theme.fg_light
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 6
                                                opacity: 0.4
                                                renderType: Text.NativeRendering
                                            }
                                        }

                                        // Baseline
                                        Item {
                                            width: parent.width
                                            height: 1

                                            Rectangle {
                                                width: parent.width - 24
                                                height: 1
                                                color: theme.fg_light
                                                opacity: 0.08
                                            }

                                            Text {
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "0"
                                                color: theme.fg_light
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 6
                                                opacity: 0.4
                                                renderType: Text.NativeRendering
                                            }
                                        }
                                    }

                                    Row {
                                        id: chartRow

                                        anchors.bottom: parent.bottom
                                        anchors.bottomMargin: 16
                                        anchors.left: parent.left
                                        width: parent.width - 24
                                        spacing: (width - (24 * 7)) / 23

                                        Repeater {
                                            model: root.screentimeHourly

                                            delegate: Item {
                                                width: 7
                                                height: 33

                                                Rectangle {
                                                    anchors.bottom: parent.bottom
                                                    width: parent.width
                                                    height: modelData > 0 ? Math.max(1, (modelData / Math.max(1, chartContainer.maxVal)) * 32) : 0
                                                    color: theme.accent
                                                    radius: 1
                                                }
                                            }
                                        }
                                    }

                                    // Timeline Labels Row (perfectly aligned under each hour)
                                    Row {
                                        anchors.top: chartRow.bottom
                                        anchors.topMargin: 2
                                        anchors.left: chartRow.left
                                        width: chartRow.width
                                        spacing: chartRow.spacing

                                        Repeater {
                                            model: 24

                                            delegate: Item {
                                                width: 7
                                                height: 10

                                                Text {
                                                    anchors.horizontalCenter: parent.horizontalCenter
                                                    text: {
                                                        if (index === 0)
                                                            return "12 AM";

                                                        if (index === 3)
                                                            return "3 AM";

                                                        if (index === 6)
                                                            return "6 AM";

                                                        if (index === 9)
                                                            return "9 AM";

                                                        if (index === 12)
                                                            return "12 PM";

                                                        if (index === 15)
                                                            return "3 PM";

                                                        if (index === 18)
                                                            return "6 PM";

                                                        if (index === 21)
                                                            return "9 PM";

                                                        return "";
                                                    }
                                                    color: theme.fg_light
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 6
                                                    opacity: 0.5
                                                    renderType: Text.NativeRendering
                                                }
                                            }
                                        }
                                    }
                                }

                                // Top Apps list
                                Flickable {
                                    id: flickableApps

                                    width: parent.width
                                    height: Math.min(86, contentHeight)
                                    contentHeight: appsColumn.height
                                    clip: true
                                    boundsBehavior: Flickable.StopAtBounds

                                    MouseArea {
                                        anchors.fill: parent
                                        onWheel: wheel => {
                                            flickableApps.contentY = Math.max(0, Math.min(flickableApps.contentHeight - flickableApps.height, flickableApps.contentY - wheel.angleDelta.y));
                                        }
                                    }

                                    Column {
                                        id: appsColumn

                                        width: parent.width
                                        spacing: 4

                                        Repeater {
                                            model: root.screentimeApps

                                            delegate: Item {
                                                width: parent.width
                                                height: 14

                                                // Progress Track (Background)
                                                Rectangle {
                                                    anchors.fill: parent
                                                    color: theme.bg_light
                                                    opacity: 0.05
                                                }

                                                // Progress Fill (Accent color bg)
                                                Rectangle {
                                                    anchors.left: parent.left
                                                    anchors.top: parent.top
                                                    anchors.bottom: parent.bottom
                                                    width: parent.width * (modelData.percentage / 100)
                                                    color: theme.accent
                                                    opacity: 0.15
                                                }

                                                // Icon
                                                Image {
                                                    id: appIcon

                                                    width: 10
                                                    height: 10
                                                    anchors.left: parent.left
                                                    anchors.leftMargin: 6
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    source: {
                                                        var iconName = root.iconFromString(modelData.class);
                                                        return iconName ? "image://icon/" + iconName : "image://icon/unknown";
                                                    }
                                                    fillMode: Image.PreserveAspectFit
                                                    asynchronous: true
                                                    onStatusChanged: {
                                                        if (status === Image.Error)
                                                            source = "image://icon/unknown";
                                                    }
                                                }

                                                // App Class Name
                                                Text {
                                                    id: appName

                                                    anchors.left: appIcon.right
                                                    anchors.leftMargin: 6
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: modelData.class
                                                    color: theme.fg
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 8
                                                    font.bold: true
                                                    renderType: Text.NativeRendering
                                                }

                                                // App Time and Percentage
                                                Text {
                                                    anchors.right: parent.right
                                                    anchors.rightMargin: 6
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: modelData.time + " (" + modelData.percentage + "%)"
                                                    color: theme.fg_light
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 7
                                                    renderType: Text.NativeRendering
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                width: parent.width
                                height: 1
                                color: theme.accent
                                opacity: 0.15
                            }

                            // --- SECTION 0: CLOCK & CALENDAR ---
                            Row {
                                width: parent.width
                                spacing: 10

                                // Left side: Concise Calendar & Nav Buttons wrapper
                                Item {
                                    id: calendarWrapper

                                    width: 155
                                    height: calCol.implicitHeight

                                    Column {
                                        id: calCol

                                        anchors.left: parent.left
                                        anchors.top: parent.top
                                        width: 145
                                        spacing: 4

                                        // Calendar Month/Year Header
                                        Text {
                                            text: {
                                                var date = new Date();
                                                date.setMonth(date.getMonth() + root.calendarMonthOffset);
                                                var months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
                                                return months[date.getMonth()] + " " + date.getFullYear();
                                            }
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true
                                            opacity: 0.8
                                            renderType: Text.NativeRendering
                                        }

                                        // Days of week header
                                        Row {
                                            width: parent.width

                                            Repeater {
                                                model: ["S", "M", "T", "W", "T", "F", "S"]

                                                delegate: Item {
                                                    width: parent.width / 7
                                                    height: 12

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: modelData
                                                        color: theme.accent
                                                        opacity: 0.5
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 7
                                                        font.bold: true
                                                        renderType: Text.NativeRendering
                                                    }
                                                }
                                            }
                                        }

                                        // Days Grid
                                        Grid {
                                            width: parent.width
                                            columns: 7
                                            rowSpacing: 3
                                            columnSpacing: 0

                                            Repeater {
                                                model: root.getCalendarDays(root.calendarMonthOffset)

                                                delegate: Rectangle {
                                                    width: parent.width / 7
                                                    height: 13
                                                    color: modelData.isToday ? theme.accent : "transparent"
                                                    border.width: 0
                                                    radius: 1

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: String(modelData.day)
                                                        color: modelData.isToday ? theme.bg : theme.accent
                                                        opacity: modelData.isToday ? 1 : (modelData.isCurrentMonth ? 0.85 : 0.25)
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 7
                                                        font.bold: modelData.isToday
                                                        renderType: Text.NativeRendering
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // Previous Month Button (Top Right)
                                    Text {
                                        id: prevMonthBtn

                                        anchors.top: parent.top
                                        anchors.right: parent.right
                                        text: ""
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        font.bold: true
                                        opacity: 0.6
                                        renderType: Text.NativeRendering

                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: root.calendarMonthOffset -= 1
                                        }

                                        Rectangle {
                                            anchors.fill: parent
                                            color: (win.activeSection === 1 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                            radius: 0
                                        }
                                    }

                                    // Next Month Button (Bottom Right)
                                    Text {
                                        id: nextMonthBtn

                                        anchors.bottom: parent.bottom
                                        anchors.right: parent.right
                                        anchors.bottomMargin: 2
                                        text: ""
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        font.bold: true
                                        opacity: 0.6
                                        renderType: Text.NativeRendering

                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: root.calendarMonthOffset += 1
                                        }

                                        Rectangle {
                                            anchors.fill: parent
                                            color: (win.activeSection === 1 && win.activeSubIndex === 1) ? win.focusHighlightColor : "transparent"
                                            radius: 0
                                        }
                                    }
                                }

                                // Right side: Vertical Time
                                Column {
                                    width: parent.width - 165
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: root.hourStr
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 22
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                        anchors.horizontalCenter: parent.horizontalCenter
                                    }

                                    Text {
                                        text: root.minStr
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 22
                                        font.bold: false
                                        renderType: Text.NativeRendering
                                        anchors.horizontalCenter: parent.horizontalCenter
                                    }

                                    Row {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        spacing: 2

                                        Text {
                                            text: root.secStr
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 9
                                            renderType: Text.NativeRendering
                                        }

                                        Text {
                                            text: root.ampmStr
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 9
                                            font.bold: false
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    Item {
                                        width: 1
                                        height: 6
                                    }

                                    Text {
                                        text: "X"
                                        color: theme.accent
                                        opacity: 0.4
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                        anchors.horizontalCenter: parent.horizontalCenter
                                    }

                                    Item {
                                        width: 1
                                        height: 6
                                    }

                                    Text {
                                        text: root.uptimeStr.replace("UP ", "")
                                        color: theme.accent
                                        opacity: 0.75
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: false
                                        renderType: Text.NativeRendering
                                        anchors.horizontalCenter: parent.horizontalCenter
                                    }
                                }
                            }

                            // --- SECTION 1 & 2: NOTIFICATIONS HEADER & LIST ---
                            Column {
                                width: parent.width
                                spacing: 4

                                // Header & Actions
                                Item {
                                    width: parent.width
                                    height: 16

                                    Text {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "Notifications"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 10
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                    }

                                    Row {
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 4

                                        Rectangle {
                                            id: dndToggleBtn
                                            width: 18
                                            height: 18
                                            anchors.verticalCenter: parent.verticalCenter
                                            color: (root.dndEnabled || dndMouseArea.containsMouse) ? theme.accent : "transparent"
                                            border.width: 0
                                            radius: 0

                                            Text {
                                                id: dndTxt
                                                anchors.centerIn: parent
                                                text: root.dndEnabled ? "󰂛" : "󰂚"
                                                color: (root.dndEnabled || dndMouseArea.containsMouse) ? theme.bg : theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 10
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: dndMouseArea
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    root.dndEnabled = !root.dndEnabled;
                                                    Quickshell.execDetached(["quickshell", "-c", "notifications", "ipc", "call", "notifications", "toggleDnd"]);
                                                }
                                            }
                                        }

                                        Rectangle {
                                            id: clearAllBtn
                                            width: 18
                                            height: 18
                                            anchors.verticalCenter: parent.verticalCenter
                                            enabled: root.activeNotifs.length > 0 && !root.clearingNotifications
                                            color: clearAllMouse.containsMouse ? Qt.alpha(theme.accent, 0.14) : ((win.activeSection === 2 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent")
                                            opacity: enabled ? 1 : 0.38
                                            Accessible.name: "Clear all notifications"

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 140
                                                }
                                            }
                                            Behavior on opacity {
                                                NumberAnimation {
                                                    duration: 140
                                                }
                                            }

                                            Text {
                                                anchors.centerIn: parent
                                                text: "󰎟"
                                                color: clearAllMouse.containsMouse ? theme.fg : theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 10
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: clearAllMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.clearNotifications()
                                            }
                                        }
                                    }
                                }

                                // Active Notifications list
                                Column {
                                    width: parent.width

                                    Item {
                                        id: activeScrollArea
                                        readonly property int maxListHeight: 200
                                        readonly property bool hasCards: root.shownActiveNotifs.length > 0
                                        property int firstExitingIndex: 0
                                        width: parent.width
                                        height: hasCards ? Math.min(maxListHeight, activeContent.implicitHeight) : emptyActive.height
                                        clip: true

                                        Behavior on height {
                                            enabled: win.isLoaded
                                            NumberAnimation {
                                                duration: 175
                                                easing.type: Easing.OutCubic
                                            }
                                        }

                                        Connections {
                                            target: root
                                            function onClearingNotificationsChanged() {
                                                if (!root.clearingNotifications)
                                                    return;
                                                if (win.activeSection === 2)
                                                    win.activeSubIndex = 0;
                                                activeFlickable.cancelFlick();
                                                for (let index = 0; index < activeCards.count; index++) {
                                                    const item = activeCards.itemAt(index);
                                                    if (item && item.y + item.height > activeFlickable.contentY) {
                                                        activeScrollArea.firstExitingIndex = index;
                                                        break;
                                                    }
                                                }
                                            }
                                        }

                                        Flickable {
                                            id: activeFlickable
                                            anchors.fill: parent
                                            contentWidth: width
                                            contentHeight: activeContent.implicitHeight
                                            clip: true
                                            boundsBehavior: Flickable.StopAtBounds
                                            flickableDirection: Flickable.VerticalFlick
                                            interactive: !root.clearingNotifications && contentHeight > height

                                            WheelHandler {
                                                enabled: activeFlickable.interactive
                                                onWheel: event => {
                                                    var maxY = Math.max(0, activeFlickable.contentHeight - activeFlickable.height);
                                                    activeFlickable.contentY = Math.max(0, Math.min(maxY, activeFlickable.contentY - event.angleDelta.y * 0.6));
                                                    event.accepted = true;
                                                }
                                            }

                                            Column {
                                                id: activeContent
                                                width: activeFlickable.contentHeight > activeFlickable.height ? (parent.width - 6) : parent.width
                                                spacing: 4

                                                Repeater {
                                                    id: activeCards
                                                    model: root.shownActiveNotifs

                                                    delegate: NotifCard {
                                                        id: activeCard
                                                        required property var modelData
                                                        required property int index
                                                        readonly property real exitProgress: {
                                                            if (!root.clearingNotifications)
                                                                return 0;
                                                            const offset = Math.min(5, Math.max(0, index - activeScrollArea.firstExitingIndex)) * 0.055;
                                                            const progress = Math.max(0, Math.min(1, (root.clearProgress - offset) / 0.725));
                                                            return 1 - Math.pow(1 - progress, 2);
                                                        }

                                                        itemData: modelData
                                                        isHistory: false
                                                        themeObj: theme
                                                        expandedMap: root.expandedNotifIds
                                                        keyboardFocused: win.activeSection === 2 && win.activeSubIndex === index + 1
                                                        enabled: !root.clearingNotifications
                                                        opacity: 1 - exitProgress
                                                        transform: Translate {
                                                            x: 16 * activeCard.exitProgress
                                                        }
                                                        onToggleExpand: k => root.toggleNotifExpand(k)
                                                        onDismissClicked: k => {
                                                            Quickshell.execDetached(["quickshell", "-c", "notifications", "ipc", "call", "notifications", "dismissId", k]);
                                                            root.triggerRefresh();
                                                        }
                                                        onActivateClicked: k => {
                                                            Quickshell.execDetached(["quickshell", "-c", "notifications", "ipc", "call", "notifications", "openById", k]);
                                                            root.triggerRefresh();
                                                        }
                                                        onActionClicked: (k, aid) => {
                                                            Quickshell.execDetached(["quickshell", "-c", "notifications", "ipc", "call", "notifications", "invokeById", k, aid]);
                                                            root.triggerRefresh();
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        Text {
                                            id: emptyActive
                                            text: "No active notifications"
                                            color: theme.secondary
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            renderType: Text.NativeRendering
                                            opacity: activeScrollArea.hasCards ? 0 : 0.78
                                            Behavior on opacity {
                                                NumberAnimation {
                                                    duration: 160
                                                }
                                            }
                                        }

                                        Rectangle {
                                            visible: activeFlickable.contentHeight > activeFlickable.height + 1
                                            anchors.right: parent.right
                                            width: 2
                                            y: activeFlickable.visibleArea.yPosition * parent.height
                                            height: Math.max(18, activeFlickable.visibleArea.heightRatio * parent.height)
                                            color: theme.accent
                                            opacity: 0.45 * (1 - root.clearProgress)
                                        }
                                    }
                                }
                            }

                            // --- SECTION 3: HISTORY ---
                            Column {
                                width: parent.width
                                spacing: 6

                                Item {
                                    width: parent.width
                                    height: 16

                                    Rectangle {
                                        anchors.fill: historyTitleRow
                                        color: (win.activeSection === 3 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Row {
                                        id: historyTitleRow

                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 4

                                        Text {
                                            text: root.historyExpanded ? "" : ""
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true
                                            opacity: 0.6
                                            renderType: Text.NativeRendering
                                        }

                                        Text {
                                            text: root.shownHistoryNotifs.length > 0 ? ("History (" + root.shownHistoryNotifs.length + ")") : "History"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true
                                            opacity: 0.6
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: historyTitleRow
                                        onClicked: {
                                            root.historyExpanded = !root.historyExpanded;
                                        }
                                    }

                                    Row {
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 4

                                        HistoryAction {
                                            id: restoreHistoryButton
                                            glyph: "󰑓"
                                            label: "Restore last notification"
                                            available: root.historyActionsEnabled
                                            keyboardFocused: win.activeSection === 3 && win.activeSubIndex === 1
                                            onClicked: root.runHistoryAction("restoreLast")
                                        }

                                        HistoryAction {
                                            id: clearHistoryButton
                                            glyph: "󰩹"
                                            label: "Clear notification history"
                                            destructive: true
                                            available: root.historyActionsEnabled
                                            keyboardFocused: win.activeSection === 3 && win.activeSubIndex === 2
                                            onClicked: root.runHistoryAction("clearHistory")
                                        }
                                    }

                                    Connections {
                                        target: root
                                        function onShownHistoryNotifsChanged() {
                                            if (win.activeSection === 3 && !root.shownHistoryNotifs.length)
                                                win.activeSubIndex = 0;
                                        }
                                    }
                                }

                                Item {
                                    id: historyScrollArea
                                    readonly property int maxListHeight: 190
                                    width: parent.width
                                    height: root.historyExpanded ? Math.min(maxListHeight, historyContent.implicitHeight) : 0
                                    clip: true

                                    Flickable {
                                        id: historyFlickable
                                        anchors.fill: parent
                                        contentWidth: width
                                        contentHeight: historyContent.implicitHeight
                                        clip: true
                                        boundsBehavior: Flickable.StopAtBounds
                                        flickableDirection: Flickable.VerticalFlick
                                        interactive: contentHeight > height

                                        Connections {
                                            target: root
                                            function onHistoryExpandedChanged() {
                                                if (root.historyExpanded)
                                                    historyFlickable.contentY = 0;
                                            }
                                        }

                                        WheelHandler {
                                            enabled: historyFlickable.contentHeight > historyFlickable.height
                                            onWheel: event => {
                                                var maxY = Math.max(0, historyFlickable.contentHeight - historyFlickable.height);
                                                historyFlickable.contentY = Math.max(0, Math.min(maxY, historyFlickable.contentY - event.angleDelta.y * 0.6));
                                                event.accepted = true;
                                            }
                                        }

                                        Column {
                                            id: historyContent

                                            width: historyFlickable.contentHeight > historyFlickable.height ? (parent.width - 6) : parent.width
                                            spacing: 4

                                            Text {
                                                text: "No history"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                opacity: 0.4
                                                renderType: Text.NativeRendering
                                                visible: root.shownHistoryNotifs.length === 0
                                            }

                                            Repeater {
                                                model: root.shownHistoryNotifs

                                                delegate: NotifCard {
                                                    required property var modelData
                                                    required property int index
                                                    itemData: modelData
                                                    isHistory: true
                                                    themeObj: theme
                                                    expandedMap: root.expandedNotifIds
                                                    onToggleExpand: k => root.toggleNotifExpand(k)
                                                }
                                            }
                                        }
                                    }

                                    Rectangle {
                                        visible: root.historyExpanded && historyFlickable.contentHeight > historyFlickable.height + 1
                                        anchors.right: parent.right
                                        width: 2
                                        y: historyFlickable.visibleArea.yPosition * parent.height
                                        height: Math.max(18, historyFlickable.visibleArea.heightRatio * parent.height)
                                        color: theme.accent
                                        opacity: 0.45
                                    }

                                    Behavior on height {
                                        NumberAnimation {
                                            duration: 180
                                            easing.type: Easing.InOutQuad
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                width: parent.width
                                height: 1
                                color: theme.accent
                                opacity: 0.15
                            }

                            Row {
                                width: parent.width

                                // Volume Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnVol

                                        anchors.centerIn: parent
                                        text: root.audioMuted ? "󰝟" : "󰕾"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Volume (SUPER+SHIFT+M)";
                                            popupBg.hoveredButton = parent;
                                            btnVol.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnVol.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "volume_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // Network Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 1) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnNet

                                        anchors.centerIn: parent
                                        text: root.wifiEnabled ? "󰖩" : "󰖪"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Network (SUPER+SHIFT+W)";
                                            popupBg.hoveredButton = parent;
                                            btnNet.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnNet.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "network_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // Bluetooth Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 2) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnBt

                                        anchors.centerIn: parent
                                        text: root.btEnabled ? "󰂯" : "󰂲"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Bluetooth (SUPER+SHIFT+F)";
                                            popupBg.hoveredButton = parent;
                                            btnBt.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnBt.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "bluetooth_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // Brightness Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 3) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnBright

                                        anchors.centerIn: parent
                                        text: "󰃠"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Brightness (SUPER+SHIFT+B)";
                                            popupBg.hoveredButton = parent;
                                            btnBright.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnBright.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "brightness_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // Battery Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 4) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnBat

                                        anchors.centerIn: parent
                                        text: "󰁹"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Battery";
                                            popupBg.hoveredButton = parent;
                                            btnBat.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnBat.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "battery_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // System Monitor Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 5) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnSysmon

                                        anchors.centerIn: parent
                                        text: ""
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "System Monitor";
                                            popupBg.hoveredButton = parent;
                                            btnSysmon.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnSysmon.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "sysmon_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }
                            }

                            Row {
                                width: parent.width

                                // Podman Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 6) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnPodman

                                        anchors.centerIn: parent
                                        text: ""
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Podman (SUPER+ALT+/)";
                                            popupBg.hoveredButton = parent;
                                            btnPodman.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnPodman.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "podman_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // Emoji Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 7) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnEmoji

                                        anchors.centerIn: parent
                                        text: "󰙃"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Emoji (SUPER+,)";
                                            popupBg.hoveredButton = parent;
                                            btnEmoji.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnEmoji.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "emoji_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // Media Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 8) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnOcr

                                        anchors.centerIn: parent
                                        text: ""
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Media (SUPER+G)";
                                            popupBg.hoveredButton = parent;
                                            btnOcr.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnOcr.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "media_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // Virtual Machine Manager
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 9) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnVmm

                                        anchors.centerIn: parent
                                        text: ""
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Virtual Machine (SUPER+SHIFT+V)";
                                            popupBg.hoveredButton = parent;
                                            btnVmm.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnVmm.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "vm_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // Colorscheme Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 10) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnColorscheme

                                        anchors.centerIn: parent
                                        text: ""
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Colorscheme (SUPER+ALT+C)";
                                            popupBg.hoveredButton = parent;
                                            btnColorscheme.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnColorscheme.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "colorscheme_popup"]);
                                            win.closePopup();
                                        }
                                    }
                                }

                                // Wallpaper Switcher Button
                                Item {
                                    width: parent.width / 6
                                    height: 14

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 4 && win.activeSubIndex === 11) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Text {
                                        id: btnWallpaper

                                        anchors.centerIn: parent
                                        text: ""
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 12
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            tooltipHideTimer.stop();
                                            popupBg.hoveredButtonName = "Wallpaper (SUPER+ALT+W)";
                                            popupBg.hoveredButton = parent;
                                            btnWallpaper.opacity = 0.7;
                                        }
                                        onExited: {
                                            tooltipHideTimer.restart();
                                            btnWallpaper.opacity = 1;
                                        }
                                        onClicked: {
                                            Quickshell.execDetached(["quickshell", "--config", "wallpaper_switcher"]);
                                            win.closePopup();
                                        }
                                    }
                                }
                            }

                            // Pomodoro Timer Control Column Wrapper
                            Column {
                                width: parent.width
                                spacing: 1

                                Rectangle {
                                    width: parent.width
                                    height: 1
                                    color: theme.accent
                                    opacity: 0.1
                                }

                                Text {
                                    text: "Pomodoro"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                    topPadding: 5
                                    bottomPadding: 1
                                }

                                Row {
                                    id: pomoMainRow

                                    width: parent.width
                                    height: 16
                                    spacing: 4

                                    Text {
                                        id: pomoIconText

                                        text: "󰔛"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        renderType: Text.NativeRendering
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    // Input Box (or Countdown Label if active)
                                    Item {
                                        id: pomoInputBox

                                        width: root.pomoActive ? 34 : 20
                                        height: 12
                                        anchors.verticalCenter: parent.verticalCenter

                                        Rectangle {
                                            anchors.fill: parent
                                            color: (win.activeSection === 5 && win.activeSubIndex === 0 && !root.pomoActive) ? win.focusHighlightColor : "transparent"
                                            radius: 0
                                        }

                                        TextInput {
                                            id: pomoInput

                                            anchors.fill: parent
                                            verticalAlignment: TextInput.AlignVCenter
                                            horizontalAlignment: TextInput.AlignHCenter
                                            text: root.pomoActive ? root.formatPomoTime(root.pomoTimeLeft) : String(Math.round(root.pomoDuration / 60))
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            selectByMouse: true
                                            inputMethodHints: Qt.ImhDigitsOnly
                                            enabled: !root.pomoActive
                                            renderType: Text.NativeRendering
                                            onAccepted: {
                                                var val = parseInt(text);
                                                if (!isNaN(val) && val > 0)
                                                    root.pomoDuration = val * 60;
                                            }
                                        }

                                        Rectangle {
                                            width: parent.width
                                            height: 1
                                            color: theme.accent
                                            opacity: 0.3
                                            anchors.bottom: parent.bottom
                                            visible: !root.pomoActive
                                        }
                                    }

                                    // Presets Row
                                    Row {
                                        id: pomoPresetsRow

                                        spacing: 4
                                        anchors.verticalCenter: parent.verticalCenter
                                        visible: !root.pomoActive

                                        Repeater {
                                            model: [5, 10, 25, 50]

                                            delegate: Text {
                                                text: modelData + "m"
                                                color: (root.pomoDuration === modelData * 60) ? theme.accent : "#a89984"
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                renderType: Text.NativeRendering

                                                Rectangle {
                                                    anchors.fill: parent
                                                    color: (win.activeSection === 5 && win.activeSubIndex === (index + 1) && !root.pomoActive) ? win.focusHighlightColor : "transparent"
                                                    radius: 0
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    onClicked: {
                                                        root.pomoDuration = modelData * 60;
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // Animated progress bar (only when active)
                                    Rectangle {
                                        id: pomoProgressBar

                                        width: parent.width - pomoIconText.implicitWidth - pomoInputBox.width - pomoActionsRow.implicitWidth - (pomoMainRow.spacing * 4)
                                        height: 2
                                        color: theme.bg_light
                                        anchors.verticalCenter: parent.verticalCenter
                                        visible: root.pomoActive

                                        Rectangle {
                                            height: parent.height
                                            width: parent.width * (root.pomoTimeLeft / root.pomoDuration)
                                            color: theme.accent

                                            Behavior on width {
                                                NumberAnimation {
                                                    duration: 250
                                                    easing.type: Easing.OutCubic
                                                }
                                            }
                                        }
                                    }

                                    // Spacer to push actions to the right (only when inactive)
                                    Item {
                                        id: pomoSpacer

                                        width: parent.width - pomoIconText.implicitWidth - pomoInputBox.width - pomoPresetsRow.implicitWidth - pomoActionsRow.implicitWidth - (pomoMainRow.spacing * 5)
                                        height: 1
                                        visible: !root.pomoActive
                                    }

                                    // Actions
                                    Row {
                                        id: pomoActionsRow

                                        spacing: 4
                                        anchors.verticalCenter: parent.verticalCenter

                                        Text {
                                            text: root.pomoActive ? (root.pomoPaused ? "Resume" : "Pause") : "Start"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true
                                            renderType: Text.NativeRendering

                                            Rectangle {
                                                anchors.fill: parent
                                                color: (win.activeSection === 5 && win.activeSubIndex === 0 && root.pomoActive) || (win.activeSection === 5 && win.activeSubIndex === 5 && !root.pomoActive) ? win.focusHighlightColor : "transparent"
                                                radius: 0
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: {
                                                    if (!root.pomoActive) {
                                                        var val = parseInt(pomoInput.text);
                                                        if (!isNaN(val) && val > 0)
                                                            root.pomoDuration = val * 60;

                                                        root.pomoActive = true;
                                                        root.pomoPaused = false;
                                                        root.pomoEndTime = Date.now() + root.pomoDuration * 1000;
                                                        root.pomoTimeLeft = root.pomoDuration;
                                                    } else if (root.pomoPaused) {
                                                        root.pomoPaused = false;
                                                        root.pomoEndTime = Date.now() + root.pomoPausedTimeLeft * 1000;
                                                        root.pomoTimeLeft = root.pomoPausedTimeLeft;
                                                    } else {
                                                        root.pomoPaused = true;
                                                        root.pomoPausedTimeLeft = root.pomoTimeLeft;
                                                    }
                                                    root.savePomoState();
                                                }
                                            }
                                        }

                                        Text {
                                            text: "Reset"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                            visible: root.pomoActive

                                            Rectangle {
                                                anchors.fill: parent
                                                color: (win.activeSection === 5 && win.activeSubIndex === 1 && root.pomoActive) ? win.focusHighlightColor : "transparent"
                                                radius: 0
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: {
                                                    root.pomoActive = false;
                                                    root.pomoPaused = false;
                                                    root.pomoTimeLeft = 0;
                                                    root.pomoEndTime = 0;
                                                    root.savePomoState();
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Custom Tooltip Overlay for bottom buttons
                        Rectangle {
                            id: btnTooltip

                            visible: opacity > 0
                            opacity: popupBg.hoveredButtonName !== "" ? 1 : 0
                            z: 100000
                            x: popupBg.hoveredButton ? Math.min(Math.max(popupBg.hoveredButton.mapToItem(popupBg, 0, 0).x + (popupBg.hoveredButton.width - width) / 2, 8), popupBg.width - width - 8) : 0
                            y: popupBg.hoveredButton ? (popupBg.hoveredButton.mapToItem(popupBg, 0, 0).y - height - 6) : 0
                            width: tooltipText.implicitWidth + 12
                            height: tooltipText.implicitHeight + 6
                            color: theme.bg_dark
                            border.width: 1
                            border.color: theme.accent
                            radius: 2

                            Text {
                                id: tooltipText

                                text: popupBg.hoveredButtonName
                                color: theme.accent
                                font.pixelSize: 9
                                font.family: "FiraCode Nerd Font"
                                font.bold: true
                                anchors.centerIn: parent
                                renderType: Text.NativeRendering
                            }

                            Behavior on opacity {
                                NumberAnimation {
                                    duration: 100
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
