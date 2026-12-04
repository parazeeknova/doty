//@ pragma UseQApplication
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.SystemTray
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    readonly property string statePath: Qt.resolvedUrl("./state.json")
    property string message: ""
    property string kind: "info"
    property bool visibleNow: false
    property var media: null
    property var mediaSources: []
    property string currentMediaSource: ""
    property string sunsetState: "Off"
    property bool caffeineActive: false
    property bool isInitialLoad: true
    property int lastKbdBrightness: -1
    property int kbdPollCount: 0
    property string lastPlatformProfile: ""
    property string pendingPowerAdjustment: ""
    property var pendingPowerSource: ({})
    property int powerCapacity: 0
    readonly property bool showingPower: kind === "power-ac" || kind === "power-battery"
    property int trayItemCount: 0
    property bool pomoActive: false
    property double pomoEndTime: 0
    property int pomoDuration: 1500
    property bool pomoPaused: false
    property int pomoPausedTimeLeft: 0
    property int pomoTimeLeft: 0
    property bool pomoHovered: false
    property bool pomoShowAlways: false

    function formatPomoTime(secs) {
        var m = Math.floor(secs / 60);
        var s = secs % 60;
        return (m < 10 ? "0" + m : m) + ":" + (s < 10 ? "0" + s : s);
    }

    function resetPomoShowTimer() {
        root.pomoShowAlways = true;
        pomoShowTimer.restart();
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

    function updateTrayCount() {
        if (SystemTray.items !== undefined && SystemTray.items !== null) {
            try {
                trayItemCount = SystemTray.items.rowCount();
            } catch (e) {
                trayItemCount = 0;
            }
        } else {
            trayItemCount = 0;
        }
    }

    function getPercentage(msg) {
        var match = msg.match(/(\d+)%/);
        return match ? parseInt(match[1]) : -1;
    }

    function getPrefix(msg) {
        var match = msg.match(/^(.*?)\s+\d+%/);
        return match ? match[1] : msg;
    }

    function getPercentText(msg) {
        var match = msg.match(/(\d+%)/);
        return match ? match[1] : "";
    }

    function isOverdriveVolume(msg) {
        return msg.toLowerCase().includes("volume") && getPercentage(msg) > 100;
    }

    function currentMediaSourceIndex() {
        for (var i = 0; i < root.mediaSources.length; i++) {
            if (root.mediaSources[i].name === root.currentMediaSource)
                return i;
        }
        return -1;
    }

    function getIcon(msg) {
        var lower = msg.toLowerCase();
        // Volume
        if (lower.includes("volume")) {
            if (lower.includes("mute"))
                return "󰝟";

            return "󰕾";
        }
        // Mic
        if (lower.includes("mic")) {
            if (lower.includes("mute"))
                return "󰍭";

            return "󰍬";
        }
        // Brightness
        if (lower.includes("kbd brightness") || lower.includes("kbdbrightness"))
            return "󰌶";

        if (lower.includes("brightness"))
            return "󰃠";

        // Profiles / Performance modes
        if (lower.includes("profile:")) {
            if (lower.includes("performance"))
                return "󰓅";

            if (lower.includes("balanced"))
                return "󰾅";

            if (lower.includes("quiet") || lower.includes("power-saver") || lower.includes("power saver"))
                return "󰾆";

            return "󰓅";
        }
        // Battery capacity & alerts
        if (lower.includes("battery")) {
            if (lower.includes("low") || lower.includes("critical") || lower.includes("dying"))
                return "󰂃";

            if (lower.includes("charging"))
                return "󰂄";

            if (lower.includes("full"))
                return "󰁹";

            return "󰁹";
        }
        if (lower.includes("charging"))
            return "󰂄";

        // Caffeine
        if (lower.includes("caffeine")) {
            if (lower.includes("on"))
                return "󰛊";

            return "󰾪";
        }
        // Sunset
        if (lower.includes("sunset")) {
            if (lower.includes("off"))
                return "󰖔";

            return "󰖚";
        }
        // Wallpaper
        if (lower.includes("wallpaper")) {
            if (lower.includes("pause"))
                return "󰏤";

            return "󰸉";
        }
        // Caps Lock
        if (lower.includes("caps"))
            return "󰪛";

        // Recording & OCR
        if (msg.includes("Recording Started"))
            return "󰑋";

        if (msg.includes("Recording Saved") || msg.includes("Recording Stopped"))
            return "󰻃";

        if (msg.includes("Extracted") || msg.includes("OCR"))
            return "󰙎";

        // Glass
        if (msg.includes("Glass:"))
            return "󰖆";

        // Pomodoro
        if (lower.includes("pomodoro"))
            return "󰔛";

        return "";
    }

    function getIconColor(msg) {
        var lower = msg.toLowerCase();
        if (msg.includes("Recording Started"))
            return theme.error;

        if (msg.includes("Recording Saved") || msg.includes("Recording Stopped"))
            return theme.accent;

        if (msg.includes("Extracted") || msg.includes("OCR"))
            return theme.tertiary;

        if (msg.includes("Glass: On"))
            return theme.accent;

        if (msg.includes("Glass: Off"))
            return theme.error;

        // Caffeine
        if (lower.includes("caffeine on"))
            return theme.accent;

        if (lower.includes("caffeine off"))
            return theme.secondary;

        // Sunset
        if (lower.includes("sunset auto") || lower.includes("sunset off"))
            return theme.secondary;

        if (lower.includes("sunset"))
            return theme.tertiary;

        // Wallpaper
        if (lower.includes("wallpaper")) {
            if (lower.includes("pause"))
                return theme.secondary;

            return theme.accent;
        }

        // Profile
        if (lower.includes("profile:")) {
            if (lower.includes("performance"))
                return theme.error;

            if (lower.includes("balanced"))
                return theme.accent;

            if (lower.includes("quiet") || lower.includes("power-saver") || lower.includes("power saver"))
                return theme.secondary;
        }
        // Caps
        if (lower.includes("caps on"))
            return theme.error;

        if (lower.includes("caps off"))
            return theme.secondary;

        // Mute and volume overdrive states
        if (lower.includes("mute") || isOverdriveVolume(msg))
            return theme.error;

        // Battery
        if (lower.includes("low battery") || lower.includes("critical battery") || lower.includes("battery dying"))
            return theme.error;

        if (lower.includes("charging") || lower.includes("battery full"))
            return theme.accent;

        if (lower.includes("battery"))
            return theme.tertiary;

        return theme.accent;
    }

    function defaultState() {
        return {
            "visible": false,
            "text": "",
            "kind": "info",
            "timeout_ms": 1200
        };
    }

    function readState() {
        try {
            var raw = stateFile.text();
            if (!raw || raw.trim() === "")
                return defaultState();

            var parsed = JSON.parse(raw);
            return {
                "visible": parsed.visible !== false,
                "text": String(parsed.text ?? ""),
                "kind": String(parsed.kind ?? "info"),
                "timeout_ms": parsed.timeout_ms ?? 1200
            };
        } catch (error) {
            return defaultState();
        }
    }

    function refreshState() {
        var state = readState();
        message = state.text;
        kind = state.kind;
        if (root.isInitialLoad) {
            visibleNow = false;
            return;
        }
        visibleNow = state.visible && state.text.length > 0;
        if (visibleNow) {
            hideTimer.interval = state.timeout_ms || 1200;
            hideTimer.restart();
            if (message.includes("volume")) {
                checkAudioStatusProc.running = false;
                checkAudioStatusProc.running = true;
            } else {
                root.media = null;
                root.mediaSources = [];
                root.currentMediaSource = "";
            }
        } else {
            hideTimer.stop();
            root.media = null;
            root.mediaSources = [];
            root.currentMediaSource = "";
        }
    }

    function showOSD(text, kind, timeout_ms) {
        message = text;
        root.kind = kind;
        visibleNow = true;
        hideTimer.interval = timeout_ms || 1200;
        hideTimer.restart();
        if (text.includes("volume")) {
            checkAudioStatusProc.running = false;
            checkAudioStatusProc.running = true;
        } else {
            root.media = null;
            root.mediaSources = [];
            root.currentMediaSource = "";
        }
    }

    function queuePowerAdjustment(text) {
        if (powerTransition.running || (root.visibleNow && root.message === text))
            return;
        root.pendingPowerAdjustment = text;
        powerAdjustment.restart();
    }

    IpcHandler {
        target: "osd"

        function powerSourceChanged(onAc: bool, capacity: int): void {
            root.pendingPowerSource = {
                onAc,
                capacity
            };
            powerAdjustment.stop();
            powerTransition.restart();
            powerSummary.restart();
            kbdBacklightFile.reload();
            platformProfileFile.reload();
        }
    }

    // Firmware and the battery daemon can emit related changes in either order.
    Timer {
        id: powerAdjustment
        interval: 400
        onTriggered: {
            if (!root.visibleNow || root.message !== root.pendingPowerAdjustment) {
                const profile = root.pendingPowerAdjustment.startsWith("profile:");
                root.showOSD(root.pendingPowerAdjustment, profile ? "good" : "info", profile ? 1500 : 1200);
            }
        }
    }

    Timer {
        id: powerTransition
        interval: 1600
    }

    Timer {
        id: powerSummary
        interval: 450
        onTriggered: {
            // A low-battery warning takes precedence over a source change.
            if (root.visibleNow && root.kind === "bad" && root.message.includes("battery"))
                return;
            const source = root.pendingPowerSource;
            root.powerCapacity = source.capacity;
            root.showOSD(source.onAc ? "AC connected" : "On battery", source.onAc ? "power-ac" : "power-battery", 2300);
        }
    }

    Component.onCompleted: {
        root.refreshState();
        SystemTray.isService = true;
        root.updateTrayCount();
    }

    Theme {
        id: theme
    }

    Timer {
        id: pomoShowTimer

        interval: 5000
        repeat: false
        onTriggered: {
            root.pomoShowAlways = false;
        }
    }

    Timer {
        id: pomoCountdownTimer

        interval: 1000
        repeat: true
        running: root.pomoActive && !root.pomoPaused
        onTriggered: {
            var diff = Math.max(0, Math.round((root.pomoEndTime - Date.now()) / 1000));
            root.pomoTimeLeft = diff;
            if (diff <= 0) {
                root.pomoActive = false;
                root.pomoTimeLeft = 0;
                root.savePomoState();
                root.showOSD("Pomodoro Finished!", "good", 5000);
                Quickshell.execDetached(["notify-send", "Pomodoro", "Time's up! Take a break."]);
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
                    root.resetPomoShowTimer();
                } else {
                    root.pomoTimeLeft = 0;
                }
            } catch (e) {
                console.log("Failed to parse pomodoro state: " + e);
            }
        }
        onFileChanged: reload()
    }

    Process {
        id: savePomoProc

        running: false
    }

    Connections {
        function onRowsInserted() {
            root.updateTrayCount();
        }

        function onRowsRemoved() {
            root.updateTrayCount();
        }

        function onModelReset() {
            root.updateTrayCount();
        }

        target: SystemTray.items
        ignoreUnknownSignals: true
    }

    Process {
        id: checkAudioStatusProc

        command: [root.homeDir + "/.config/quickshell/volume_popup/get_audio_status"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    root.media = data.media || null;
                    root.mediaSources = data.media_sources || [];
                    root.currentMediaSource = data.current_media_source || "";
                } catch (e) {
                    root.media = null;
                    root.mediaSources = [];
                    root.currentMediaSource = "";
                }
            }
        }
    }

    // Watch the current-player file. When the volume popup changes the active
    // media source, the OSD re-fetches the audio status so the displayed
    // track + indicator reflect the new player even if no volume event fires.
    FileView {
        id: currentMediaSourceFile

        path: "file:///tmp/quickshell_current_media_player"
        blockLoading: true
        watchChanges: true
        onFileChanged: {
            if (root.visibleNow && root.message.includes("volume")) {
                checkAudioStatusProc.running = false;
                checkAudioStatusProc.running = true;
            }
        }
    }

    FileView {
        id: sunsetStateFile

        path: "file://" + root.homeDir + "/.config/hypr/sunset.state"
        watchChanges: true
        onLoaded: {
            var txt = sunsetStateFile.text().trim();
            sunsetState = txt !== "" ? txt : "Off";
        }
        onFileChanged: reload()
    }

    FileView {
        id: caffeineFile

        path: "file:///tmp/caffeine-mode"
        watchChanges: true
        onLoaded: {
            var val = caffeineFile.text().trim();
            caffeineActive = val !== "";
        }
        onFileChanged: reload()
    }

    Timer {
        id: hideTimer

        interval: 1200
        repeat: false
        onTriggered: {
            root.visibleNow = false;
        }
    }

    FileView {
        id: stateFile

        path: root.statePath
        blockLoading: true
        watchChanges: true
        onFileChanged: {
            root.isInitialLoad = false;
            reload();
        }
        onLoaded: root.refreshState()
    }

    Timer {
        id: kbdPollTimer

        interval: 350
        repeat: true
        running: true
        onTriggered: {
            kbdBacklightFile.reload();
        }
    }

    FileView {
        id: kbdBacklightFile

        path: "file:///sys/class/leds/asus::kbd_backlight/brightness"
        onLoaded: {
            var val = kbdBacklightFile.text().trim();
            var intVal = parseInt(val);
            if (!isNaN(intVal)) {
                if (root.kbdPollCount > 5 && lastKbdBrightness !== -1 && lastKbdBrightness !== intVal) {
                    var pct = Math.round((intVal / 3) * 100);
                    root.queuePowerAdjustment("kbd brightness " + pct + "%");
                }
                lastKbdBrightness = intVal;
                root.kbdPollCount++;
            }
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: true
        onTriggered: platformProfileFile.reload()
    }

    FileView {
        id: platformProfileFile

        path: "file:///sys/firmware/acpi/platform_profile"
        onLoaded: {
            var val = platformProfileFile.text().trim();
            if (val !== "") {
                if (lastPlatformProfile !== "" && lastPlatformProfile !== val) {
                    var displayProfile = val.toLowerCase();
                    root.queuePowerAdjustment("profile: " + displayProfile);
                }
                lastPlatformProfile = val;
            }
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win

                required property var modelData
                property bool isShown: root.visibleNow
                property real animSlideX: -240
                property real animSlideY: -120
                property real animProgress: 0
                property real animOpacity: 0

                readonly property string lowerMsg: root.message.toLowerCase()
                readonly property bool isPercent: root.getPercentage(root.message) !== -1
                readonly property bool isMutedMsg: lowerMsg.includes("mute")
                readonly property color iconTone: root.getIconColor(root.message)
                readonly property color cardTone: (root.kind === "bad" || root.isOverdriveVolume(root.message) || isMutedMsg) ? theme.error : (root.kind === "warn" || root.kind === "power-battery" ? theme.tertiary : theme.accent)
                readonly property int endStub: 8
                readonly property int cardWidth: root.showingPower ? 196 : (isPercent ? 218 : Math.max(128, Math.min(280, Math.ceil(fallbackIcon.implicitWidth + (fallbackIcon.visible ? 6 : 0) + fallbackLabel.implicitWidth) + 24)))
                readonly property int cardHeight: Math.ceil(mainLayout.implicitHeight) + 16

                onIsShownChanged: {
                    if (isShown) {
                        var wasClosing = exitAnim.running;
                        exitAnim.stop();
                        if (!wasClosing) {
                            win.animSlideX = -win.cardWidth;
                            win.animSlideY = -win.cardHeight;
                            win.animProgress = 0;
                            win.animOpacity = 0;
                        }
                        introAnim.start();
                    } else {
                        introAnim.stop();
                        exitAnim.start();
                    }
                }

                Component.onCompleted: {
                    if (root.visibleNow) {
                        animSlideX = 0;
                        animSlideY = 0;
                        animProgress = 1;
                        animOpacity = 1;
                    } else {
                        animSlideX = -win.cardWidth;
                        animSlideY = -win.cardHeight;
                        animProgress = 0;
                        animOpacity = 0;
                    }
                }

                screen: modelData
                color: "transparent"
                focusable: false
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
                visible: root.visibleNow || exitAnim.running
                implicitWidth: cardWidth + 1
                implicitHeight: cardHeight + 1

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

                // Slide-out from bar + fade-in
                ParallelAnimation {
                    id: introAnim

                    NumberAnimation {
                        target: win
                        property: "animSlideX"
                        to: 0
                        duration: 170
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animSlideY"
                        to: 0
                        duration: 170
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animProgress"
                        to: 1
                        duration: 210
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animOpacity"
                        to: 1
                        duration: 130
                        easing.type: Easing.OutCubic
                    }
                }

                // Slide-back into bar + fade-out
                ParallelAnimation {
                    id: exitAnim

                    NumberAnimation {
                        target: win
                        property: "animSlideX"
                        to: -win.cardWidth
                        duration: 120
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animSlideY"
                        to: -win.cardHeight
                        duration: 120
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animProgress"
                        to: 0
                        duration: 140
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animOpacity"
                        to: 0
                        duration: 110
                        easing.type: Easing.InCubic
                    }
                }

                Bar.BarAttachment {
                    id: barAttachment
                    screenName: win.screen?.name ?? ""
                }

                // Full-bar seam lines extending from OSD corners along the bar edge
                Rectangle {
                    visible: barAttachment.expanded
                    readonly property real fullLen: Math.max(0, theme.floatingMode ? (cardViewport.x + 1) : (cardViewport.y + 1))
                    readonly property real curLen: fullLen * win.animProgress

                    x: theme.floatingMode ? (cardViewport.x + 1 - curLen) : 0
                    y: theme.floatingMode ? 0 : (cardViewport.y + 1 - curLen)
                    width: theme.floatingMode ? curLen : 1
                    height: theme.floatingMode ? 1 : curLen
                    color: win.cardTone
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
                    color: win.cardTone
                    opacity: win.animOpacity
                }

                Item {
                    id: cardViewport

                    x: theme.floatingMode ? (parent.width - win.cardWidth - win.endStub) : 1
                    y: theme.floatingMode ? 1 : win.endStub
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Item {
                        width: win.cardWidth
                        height: win.cardHeight
                        x: theme.floatingMode ? 0 : win.animSlideX
                        y: theme.floatingMode ? win.animSlideY : 0

                        Rectangle {
                            id: mainContainer

                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.leftMargin: !theme.floatingMode && barAttachment.expanded ? -1 : 0
                            anchors.topMargin: theme.floatingMode && barAttachment.expanded ? -1 : 0
                            width: win.cardWidth + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                            height: win.cardHeight + (theme.floatingMode && barAttachment.expanded ? 1 : 0)
                            opacity: win.animOpacity
                            color: theme.popupBgColor
                            border.width: 1
                            border.color: win.cardTone
                            radius: 0
                            antialiasing: false

                            Column {
                                id: mainLayout

                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: theme.floatingMode ? 10 : 11
                                anchors.rightMargin: 10
                                anchors.verticalCenterOffset: theme.floatingMode ? 0 : 0
                                spacing: 6

                                // Unified Header + Segmented Meter (Volume / Brightness / Kbd Backlight)
                                Column {
                                    width: parent.width
                                    spacing: 5
                                    visible: win.isPercent

                                    Item {
                                        width: parent.width
                                        height: 14

                                        Row {
                                            anchors.left: parent.left
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 6

                                            Text {
                                                text: root.getIcon(root.message)
                                                color: win.iconTone
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 11
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                                visible: text !== ""
                                            }

                                            Text {
                                                text: root.getPrefix(root.message)
                                                color: win.isMutedMsg ? theme.error : theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                font.bold: true
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                        }

                                        Text {
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: root.getPercentText(root.message)
                                            color: win.cardTone
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 9
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    Row {
                                        id: blockSlider

                                        property int totalBlocks: 20
                                        property double currentVal: root.getPercentage(root.message) / 100

                                        width: parent.width
                                        height: 5
                                        spacing: 2

                                        Repeater {
                                            model: blockSlider.totalBlocks

                                            delegate: Rectangle {
                                                width: 8
                                                height: parent.height
                                                radius: 0
                                                antialiasing: false
                                                color: (index < Math.round(blockSlider.currentVal * blockSlider.totalBlocks)) ? win.cardTone : Qt.alpha(theme.accent, 0.16)
                                            }
                                        }
                                    }
                                }

                                Column {
                                    width: parent.width
                                    spacing: 5
                                    visible: root.showingPower

                                    Text {
                                        text: (root.kind === "power-ac" ? "󰂄  " : "󰁹  ") + root.message + "  ·  " + root.powerCapacity + "%"
                                        color: win.cardTone
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 10
                                        font.bold: true
                                    }

                                    Text {
                                        text: "󰓅  Profile  " + root.lastPlatformProfile.replace(/-/g, " ")
                                        visible: root.lastPlatformProfile !== ""
                                        color: theme.fg
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                    }

                                    Text {
                                        text: "󰌶  Keyboard  " + Math.round(root.lastKbdBrightness / 3 * 100) + "%"
                                        visible: root.lastKbdBrightness >= 0
                                        color: theme.fg
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                    }
                                }

                                // Compact Status Pill (Caps, Mute, Profile, Recording, OCR, Wallpaper, Battery Alerts)
                                Row {
                                    id: fallbackRow

                                    spacing: 6
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    visible: !win.isPercent && !root.showingPower

                                    Text {
                                        id: fallbackIcon

                                        text: root.getIcon(root.message)
                                        color: win.iconTone
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 11
                                        renderType: Text.NativeRendering
                                        visible: text !== ""
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        id: fallbackLabel

                                        text: root.message
                                        color: (win.iconTone === theme.error || win.iconTone === theme.tertiary) ? win.iconTone : win.cardTone
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                // Separator for media card
                                Rectangle {
                                    width: parent.width
                                    height: 1
                                    color: Qt.alpha(theme.accent, 0.18)
                                    visible: root.media !== null && root.message.includes("volume")
                                }

                                // Media Player Sub-section (below Volume slider)
                                Row {
                                    width: parent.width
                                    spacing: 7
                                    visible: root.media !== null && root.message.includes("volume")

                                    Rectangle {
                                        width: 22
                                        height: 22
                                        color: Qt.alpha(theme.accent, 0.08)
                                        radius: 0
                                        border.width: 1
                                        border.color: Qt.alpha(theme.accent, 0.65)
                                        anchors.verticalCenter: parent.verticalCenter

                                        Image {
                                            id: artImage

                                            anchors.fill: parent
                                            anchors.margins: 1
                                            source: (root.media && root.media.art_url) ? root.media.art_url : ""
                                            fillMode: Image.PreserveAspectCrop
                                            visible: source.toString() !== ""
                                            asynchronous: true
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰎆"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 9
                                            visible: !artImage.visible
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    Column {
                                        width: parent.width - 29
                                        spacing: 2
                                        anchors.verticalCenter: parent.verticalCenter

                                        Row {
                                            width: parent.width
                                            spacing: 4

                                            Text {
                                                width: parent.width - osdSourceIndicator.implicitWidth - (osdSourceIndicator.visible ? 4 : 0)
                                                text: root.media ? root.media.title : ""
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                font.bold: true
                                                elide: Text.ElideRight
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            Row {
                                                id: osdSourceIndicator

                                                spacing: 2
                                                anchors.verticalCenter: parent.verticalCenter
                                                visible: root.mediaSources.length > 1

                                                Repeater {
                                                    model: root.mediaSources

                                                    delegate: Rectangle {
                                                        width: 3
                                                        height: 3
                                                        radius: 0
                                                        color: index === root.currentMediaSourceIndex() ? theme.accent : Qt.alpha(theme.accent, 0.25)
                                                        border.width: 1
                                                        border.color: theme.accent
                                                        opacity: index === root.currentMediaSourceIndex() ? 1 : 0.6
                                                    }
                                                }
                                            }
                                        }

                                        Text {
                                            width: parent.width
                                            text: root.media ? (root.media.artist ? root.media.artist + " • " + root.media.player : root.media.player) : ""
                                            color: Qt.alpha(theme.accent, 0.65)
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 7
                                            elide: Text.ElideRight
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }

                                // Separator for brightness metadata
                                Rectangle {
                                    width: parent.width
                                    height: 1
                                    color: Qt.alpha(theme.accent, 0.18)
                                    visible: root.message.includes("brightness") && !root.message.includes("kbd")
                                }

                                // Sunset & Caffeine/Sleep status row below brightness slider
                                Item {
                                    width: parent.width
                                    height: 11
                                    visible: root.message.includes("brightness") && !root.message.includes("kbd")

                                    Text {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "󰖚 " + root.sunsetState
                                        color: Qt.alpha(theme.accent, 0.72)
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        renderType: Text.NativeRendering
                                    }

                                    Text {
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: root.caffeineActive ? "󰛊 Caffeine: On" : "󰾪 Sleep: On"
                                        color: root.caffeineActive ? theme.accent : Qt.alpha(theme.accent, 0.72)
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

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: pomoWin

                required property var modelData

                screen: modelData
                color: "transparent"
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                visible: root.pomoActive
                implicitWidth: (root.pomoShowAlways || root.pomoHovered) ? 48 : 8
                implicitHeight: (root.pomoShowAlways || root.pomoHovered) ? 22 : 8

                anchors {
                    top: true
                    right: true
                }

                margins {
                    top: (root.pomoShowAlways || root.pomoHovered) ? (theme.floatingMode ? 24 : 4) : (theme.floatingMode ? 20 : 0)
                    right: (root.pomoShowAlways || root.pomoHovered) ? 4 : (theme.floatingMode ? 2 : 0)
                }

                Rectangle {
                    id: pomoContent

                    anchors.fill: parent
                    color: (root.pomoShowAlways || root.pomoHovered) ? theme.popupBgColor : "#01000000"
                    border.width: (root.pomoShowAlways || root.pomoHovered) ? 1 : 0
                    border.color: theme.accent
                    radius: 0
                    antialiasing: false
                    opacity: (root.pomoShowAlways || root.pomoHovered) ? 1 : 0.01

                    Row {
                        anchors.centerIn: parent
                        visible: (root.pomoShowAlways || root.pomoHovered)

                        Text {
                            text: root.formatPomoTime(root.pomoTimeLeft)
                            color: theme.accent
                            font.family: "FiraCode Nerd Font"
                            font.pixelSize: 8
                            font.bold: true
                            renderType: Text.NativeRendering
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    Behavior on opacity {
                        NumberAnimation {
                            duration: 150
                        }
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    onEntered: {
                        root.pomoHovered = true;
                        root.resetPomoShowTimer();
                    }
                    onExited: {
                        root.pomoHovered = false;
                        root.resetPomoShowTimer();
                    }
                }
            }
        }
    }
}
