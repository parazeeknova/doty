import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    // Brightness state properties
    property int screenBrightness: 80
    property int kbdBrightness: 100
    property string kbdDevice: ""
    property string sunsetState: "Off"
    property bool caffeineActive: false
    // Temporary targets for dragging/scrolling sliders
    property int pendingScreenVol: -1
    property int pendingKbdVol: -1
    property int pendingSunsetTemp: -1
    property int lastActiveSection: 0
    property int lastActiveSubIndex: 0
    property bool isKeyboardTriggered: Quickshell.env("QS_KEYBOARD") === "1"

    signal requestClose

    function triggerRefresh() {
        delayRefreshTimer.restart();
    }

    function saveFocusState(sec, sub) {
        var state = {
            "activeSection": sec,
            "activeSubIndex": sub
        };
        var stateStr = JSON.stringify(state);
        saveFocusProc.command = ["sh", "-c", "mkdir -p " + root.homeDir + "/.cache && echo '" + stateStr + "' > " + root.homeDir + "/.cache/quickshell_brightness_focus.json"];
        saveFocusProc.running = false;
        saveFocusProc.running = true;
    }

    Component.onCompleted: {
        checkStatusProc.running = true;
        focusStateFile.reload();
    }

    Process {
        id: saveFocusProc

        running: false
    }

    FileView {
        id: focusStateFile

        path: "file://" + root.homeDir + "/.cache/quickshell_brightness_focus.json"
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
                console.log("Failed to parse brightness focus state: " + e);
            }
        }
    }

    Theme {
        id: theme
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        target: "brightness_popup"
    }

    // Timer to apply brightness/temperature changes at most once every 50ms to prevent bottlenecking
    Timer {
        id: applyTimer

        interval: 50
        repeat: true
        running: true
        onTriggered: {
            if (pendingScreenVol !== -1) {
                Quickshell.execDetached(["brightnessctl", "set", pendingScreenVol + "%"]);
                // Trigger OSD
                Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "show", "brightness " + pendingScreenVol + "%", "info", "1200"]);
                pendingScreenVol = -1;
            }
            if (pendingKbdVol !== -1) {
                // Keyboard backlight is usually 0-3 on ASUS, let's map percentage to 0..3
                var val = Math.round((pendingKbdVol / 100) * 3);
                if (root.kbdDevice !== "") {
                    Quickshell.execDetached(["brightnessctl", "-d", root.kbdDevice, "set", String(val)]);
                    // Trigger OSD
                    var pct = Math.round((val / 3) * 100);
                    Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "show", "kbd brightness " + pct + "%", "info", "1200"]);
                }
                pendingKbdVol = -1;
            }
            if (pendingSunsetTemp !== -1) {
                Quickshell.execDetached([root.homeDir + "/.config/rofi/scripts/sunset.sh", String(pendingSunsetTemp)]);
                pendingSunsetTemp = -1;
            }
        }
    }

    // Process to run the Rust helper
    Process {
        id: checkStatusProc

        command: [root.homeDir + "/.config/quickshell/brightness_popup/get_brightness_status"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    root.screenBrightness = data.screen_brightness_pct;
                    root.kbdBrightness = data.kbd_brightness_pct;
                    root.kbdDevice = data.kbd_device || "";
                    root.sunsetState = data.sunset_state;
                    root.caffeineActive = data.caffeine_active;
                } catch (e) {
                    console.log("Failed to parse: " + e);
                }
            }
        }
    }

    // Periodic polling every 3 seconds
    Timer {
        id: pollTimer

        interval: 3000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            if (pendingScreenVol === -1 && pendingKbdVol === -1) {
                if (!checkStatusProc.running)
                    checkStatusProc.running = true;
            }
        }
    }

    Timer {
        id: delayRefreshTimer

        interval: 150
        repeat: false
        running: false
        onTriggered: {
            checkStatusProc.running = false;
            checkStatusProc.running = true;
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                // Screen brightness slider
                // Keyboard backlight slider
                // Night Light (Auto, Off, Temp slider if not auto)

                id: win
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: 240
                readonly property int cardHeight: mainLayout.implicitHeight + 20
                property real animSlideX: -240
                property real animSlideY: -320
                property real animProgress: 0
                property real animOpacity: 0
                property int activeSection: root.lastActiveSection
                property int activeSubIndex: root.lastActiveSubIndex
                property bool isLoaded: false
                property bool showFocusHighlight: root.isKeyboardTriggered
                property string focusHighlightColor: showFocusHighlight ? "#30d5c4a1" : "transparent"

                function getMaxItemsForSection(section) {
                    if (section === 0)
                        return 1;
                    else if (section === 1)
                        return 1;
                    else if (section === 2)
                        return root.sunsetState.toLowerCase() === "auto" ? 2 : 3;
                    else if (section === 3)
                        return 1; // Caffeine toggle button
                    return 0;
                }

                function triggerActiveElement() {
                    if (win.activeSection === 2) {
                        if (win.activeSubIndex === 0) {
                            root.sunsetState = "Auto";
                            Quickshell.execDetached([root.homeDir + "/.config/rofi/scripts/sunset.sh", "auto"]);
                            root.triggerRefresh();
                        } else if (win.activeSubIndex === 1) {
                            root.sunsetState = "Off";
                            Quickshell.execDetached([root.homeDir + "/.config/rofi/scripts/sunset.sh", "off"]);
                            root.triggerRefresh();
                        }
                    } else if (win.activeSection === 3) {
                        if (win.activeSubIndex === 0) {
                            var nextState = !root.caffeineActive;
                            root.caffeineActive = nextState;
                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/brightness_popup/caffeine"]);
                            root.triggerRefresh();
                        }
                    }
                }

                function navigateSlider(dir) {
                    if (win.activeSection === 0) {
                        var newScreen = Math.max(0, Math.min(root.screenBrightness + dir * 5, 100));
                        root.screenBrightness = newScreen;
                        root.pendingScreenVol = newScreen;
                    } else if (win.activeSection === 1) {
                        var change = dir * 33;
                        var newKbd = Math.max(0, Math.min(root.kbdBrightness + change, 100));
                        if (newKbd < 16)
                            newKbd = 0;
                        else if (newKbd < 50)
                            newKbd = 33;
                        else if (newKbd < 83)
                            newKbd = 67;
                        else
                            newKbd = 100;
                        root.kbdBrightness = newKbd;
                        root.pendingKbdVol = newKbd;
                    } else if (win.activeSection === 2 && win.activeSubIndex === 2) {
                        var current = parseInt(root.sunsetState);
                        if (isNaN(current))
                            current = 6500;

                        var target = Math.max(2800, Math.min(current + dir * 250, 6500));
                        root.sunsetState = String(target);
                        root.pendingSunsetTemp = target;
                    }
                }

                function navigateSubIndex(dir) {
                    var maxItems = getMaxItemsForSection(win.activeSection);
                    if (maxItems > 0)
                        win.activeSubIndex = (win.activeSubIndex + dir + maxItems) % maxItems;
                    else
                        win.activeSubIndex = 0;
                }

                function closePopup() {
                    if (isClosing)
                        return;

                    isClosing = true;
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
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: true
                implicitWidth: cardWidth + 1
                implicitHeight: theme.floatingMode ? (cardHeight + 1) : (cardHeight + 2 * endStub)
                Component.onCompleted: {
                    isLoaded = true;
                    win.animSlideX = -win.cardWidth;
                    win.animSlideY = -Math.max(120, win.cardHeight);
                    introAnim.start();
                }

                Connections {
                    function onRequestClose() {
                        win.closePopup();
                    }

                    target: root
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
                        from: 0.2
                        to: 1
                        duration: 140
                        easing.type: Easing.OutCubic
                    }
                }

                // Slide-out + fade-out
                ParallelAnimation {
                    id: exitAnim

                    onStopped: Qt.quit()

                    NumberAnimation {
                        target: win
                        property: "animSlideX"
                        from: 0
                        to: -win.cardWidth
                        duration: 130
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animSlideY"
                        from: 0
                        to: -Math.max(120, win.cardHeight)
                        duration: 130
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

                    x: theme.floatingMode ? (parent.width - win.cardWidth - win.endStub) : 1
                    y: theme.floatingMode ? 1 : (parent.height - win.cardHeight - win.endStub)
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Rectangle {
                        x: theme.floatingMode ? 0 : (win.animSlideX - (barAttachment.expanded ? 1 : 0))
                        y: theme.floatingMode ? (win.animSlideY - (barAttachment.expanded ? 1 : 0)) : 0
                        width: parent.width + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        height: parent.height + (theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        opacity: win.animOpacity
                        color: theme.popupBgColor
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        antialiasing: false
                        focus: true
                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                win.closePopup();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Tab) {
                                win.showFocusHighlight = true;
                                var attempts = 0;
                                var nextSec = win.activeSection;
                                while (attempts < 4) {
                                    if ((event.modifiers & Qt.ShiftModifier) || (event.modifiers & Qt.ControlModifier))
                                        nextSec = (nextSec + 3) % 4;
                                    else
                                        nextSec = (nextSec + 1) % 4;
                                    if (win.getMaxItemsForSection(nextSec) > 0) {
                                        win.activeSection = nextSec;
                                        break;
                                    }
                                    attempts++;
                                }
                                win.activeSubIndex = 0;
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Right) {
                                win.showFocusHighlight = true;
                                if (win.activeSection === 0 || win.activeSection === 1 || (win.activeSection === 2 && win.activeSubIndex === 2))
                                    win.navigateSlider(1);
                                else
                                    win.navigateSubIndex(1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Left) {
                                win.showFocusHighlight = true;
                                if (win.activeSection === 0 || win.activeSection === 1 || (win.activeSection === 2 && win.activeSubIndex === 2))
                                    win.navigateSlider(-1);
                                else
                                    win.navigateSubIndex(-1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Space) {
                                win.showFocusHighlight = true;
                                win.triggerActiveElement();
                                event.accepted = true;
                            }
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

                            // --- SECTION 1: MONITOR BRIGHTNESS ---
                            Column {
                                width: parent.width
                                spacing: 3

                                Item {
                                    width: parent.width
                                    height: 14

                                    Text {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "󰃠 Brightness: " + root.screenBrightness + "%"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                    }
                                }

                                // Brightness Slider
                                Item {
                                    width: parent.width
                                    height: 8

                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.margins: -2
                                        color: (win.activeSection === 0 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Row {
                                        id: screenSliderBlocks

                                        property int totalBlocks: 15
                                        property double currentVal: root.screenBrightness / 100

                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        height: 5
                                        spacing: 1

                                        Repeater {
                                            model: screenSliderBlocks.totalBlocks

                                            delegate: Rectangle {
                                                height: parent.height
                                                width: (screenSliderBlocks.width - (screenSliderBlocks.spacing * (screenSliderBlocks.totalBlocks - 1))) / screenSliderBlocks.totalBlocks
                                                color: (index < Math.round(screenSliderBlocks.currentVal * screenSliderBlocks.totalBlocks)) ? theme.accent : theme.bg_light
                                            }
                                        }
                                    }

                                    MouseArea {
                                        function updateVol(mouseX) {
                                            var clampedX = Math.max(0, Math.min(mouseX, parent.width));
                                            var pct = Math.round((clampedX / parent.width) * 100);
                                            root.screenBrightness = pct;
                                            root.pendingScreenVol = pct;
                                        }

                                        anchors.fill: parent
                                        preventStealing: true
                                        onWheel: wheel => {
                                            var change = wheel.angleDelta.y > 0 ? 5 : -5;
                                            var newVol = Math.max(0, Math.min(root.screenBrightness + change, 100));
                                            root.screenBrightness = newVol;
                                            root.pendingScreenVol = newVol;
                                        }
                                        onPressed: mouse => {
                                            updateVol(mouse.x);
                                        }
                                        onPositionChanged: mouse => {
                                            updateVol(mouse.x);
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

                            // --- SECTION 2: KEYBOARD BACKLIGHT ---
                            Column {
                                width: parent.width
                                spacing: 3

                                Item {
                                    width: parent.width
                                    height: 14

                                    Text {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "󰥻 Keyboard Backlight: " + root.kbdBrightness + "%"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                    }
                                }

                                // Keyboard Slider
                                Item {
                                    width: parent.width
                                    height: 8

                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.margins: -2
                                        color: (win.activeSection === 1 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Row {
                                        id: kbdSliderBlocks

                                        property int totalBlocks: 15
                                        property double currentVal: root.kbdBrightness / 100

                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        height: 5
                                        spacing: 1

                                        Repeater {
                                            model: kbdSliderBlocks.totalBlocks

                                            delegate: Rectangle {
                                                height: parent.height
                                                width: (kbdSliderBlocks.width - (kbdSliderBlocks.spacing * (kbdSliderBlocks.totalBlocks - 1))) / kbdSliderBlocks.totalBlocks
                                                color: (index < Math.round(kbdSliderBlocks.currentVal * kbdSliderBlocks.totalBlocks)) ? theme.accent : theme.bg_light
                                            }
                                        }
                                    }

                                    MouseArea {
                                        function updateVol(mouseX) {
                                            var clampedX = Math.max(0, Math.min(mouseX, parent.width));
                                            var pct = Math.round((clampedX / parent.width) * 100);
                                            // Map to nearest ASUS backlight steps (0%, 33%, 67%, 100%)
                                            if (pct < 16)
                                                pct = 0;
                                            else if (pct < 50)
                                                pct = 33;
                                            else if (pct < 83)
                                                pct = 67;
                                            else
                                                pct = 100;
                                            root.kbdBrightness = pct;
                                            root.pendingKbdVol = pct;
                                        }

                                        anchors.fill: parent
                                        preventStealing: true
                                        onWheel: wheel => {
                                            var change = wheel.angleDelta.y > 0 ? 33 : -33;
                                            var newVol = Math.max(0, Math.min(root.kbdBrightness + change, 100));
                                            root.kbdBrightness = newVol;
                                            root.pendingKbdVol = newVol;
                                        }
                                        onPressed: mouse => {
                                            updateVol(mouse.x);
                                        }
                                        onPositionChanged: mouse => {
                                            updateVol(mouse.x);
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

                            // --- SECTION 3: NIGHT LIGHT (HYPRSUNSET) ---
                            Column {
                                width: parent.width
                                spacing: 4

                                Text {
                                    text: "Night Light (Hyprsunset)"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }

                                Text {
                                    text: "Current: " + root.sunsetState
                                    color: theme.accent
                                    opacity: 0.6
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    renderType: Text.NativeRendering
                                }

                                Row {
                                    spacing: 8
                                    anchors.horizontalCenter: parent.horizontalCenter

                                    // Auto Button
                                    Rectangle {
                                        width: 106
                                        height: 16
                                        color: (root.sunsetState.toLowerCase() === "auto") ? theme.accent : theme.bg_light
                                        radius: 0

                                        Rectangle {
                                            anchors.fill: parent
                                            color: (win.activeSection === 2 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                            radius: 0
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "Auto"
                                            color: (root.sunsetState.toLowerCase() === "auto") ? theme.bg : theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: {
                                                root.sunsetState = "Auto";
                                                Quickshell.execDetached([root.homeDir + "/.config/rofi/scripts/sunset.sh", "auto"]);
                                                root.triggerRefresh();
                                            }
                                        }
                                    }

                                    // Off Button
                                    Rectangle {
                                        width: 106
                                        height: 16
                                        color: (root.sunsetState.toLowerCase() === "off") ? theme.accent : theme.bg_light
                                        radius: 0

                                        Rectangle {
                                            anchors.fill: parent
                                            color: (win.activeSection === 2 && win.activeSubIndex === 1) ? win.focusHighlightColor : "transparent"
                                            radius: 0
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "Off"
                                            color: (root.sunsetState.toLowerCase() === "off") ? theme.bg : theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: {
                                                root.sunsetState = "Off";
                                                Quickshell.execDetached([root.homeDir + "/.config/rofi/scripts/sunset.sh", "off"]);
                                                root.triggerRefresh();
                                            }
                                        }
                                    }
                                }

                                // Temperature Slider (visible when not Auto/Off, or drag changes state to a custom temperature)
                                Item {
                                    width: parent.width
                                    height: 14
                                    visible: root.sunsetState.toLowerCase() !== "auto"

                                    Text {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "Temperature: " + (root.sunsetState.toLowerCase() === "off" ? "Identity (No change)" : root.sunsetState + "K")
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        opacity: 0.8
                                        renderType: Text.NativeRendering
                                    }
                                }

                                Item {
                                    width: parent.width
                                    height: 8
                                    visible: root.sunsetState.toLowerCase() !== "auto"

                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.margins: -2
                                        color: (win.activeSection === 2 && win.activeSubIndex === 2) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    Row {
                                        id: tempSliderBlocks

                                        property int totalBlocks: 15
                                        // Map temperature range 1000K (full orange) to 6500K (identity/cool)
                                        // Let's parse current temp: if off, set it to 6500.
                                        property int parsedTemp: {
                                            var t = parseInt(root.sunsetState);
                                            if (isNaN(t))
                                                return 6500;

                                            return t;
                                        }
                                        // Map range 2800K to 6500K.
                                        property double currentVal: (parsedTemp - 2800) / (6500 - 2800)

                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        height: 5
                                        spacing: 1

                                        Repeater {
                                            model: tempSliderBlocks.totalBlocks

                                            delegate: Rectangle {
                                                height: parent.height
                                                width: (tempSliderBlocks.width - (tempSliderBlocks.spacing * (tempSliderBlocks.totalBlocks - 1))) / tempSliderBlocks.totalBlocks
                                                color: (index < Math.round(tempSliderBlocks.currentVal * tempSliderBlocks.totalBlocks)) ? theme.accent : theme.bg_light
                                            }
                                        }
                                    }

                                    MouseArea {
                                        function updateTemp(mouseX) {
                                            var clampedX = Math.max(0, Math.min(mouseX, parent.width));
                                            var pct = clampedX / parent.width;
                                            var target = Math.round(2800 + pct * (6500 - 2800));
                                            // Round to nearest 50K
                                            target = Math.round(target / 50) * 50;
                                            target = Math.max(2800, Math.min(target, 6500));
                                            root.sunsetState = String(target);
                                            root.pendingSunsetTemp = target;
                                        }

                                        anchors.fill: parent
                                        preventStealing: true
                                        onWheel: wheel => {
                                            var current = tempSliderBlocks.parsedTemp;
                                            var change = wheel.angleDelta.y > 0 ? 250 : -250;
                                            var target = Math.max(2800, Math.min(current + change, 6500));
                                            root.sunsetState = String(target);
                                            root.pendingSunsetTemp = target;
                                        }
                                        onPressed: mouse => {
                                            updateTemp(mouse.x);
                                        }
                                        onPositionChanged: mouse => {
                                            updateTemp(mouse.x);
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

                            // --- SECTION 4: TOGGLES (CAFFEINE & SLEEP) ---
                            Row {
                                width: parent.width
                                spacing: 20
                                anchors.horizontalCenter: parent.horizontalCenter

                                // Caffeine Toggle Button
                                Text {
                                    id: caffeineToggle

                                    text: "Caffeine: " + (root.caffeineActive ? "On" : "Off")
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    renderType: Text.NativeRendering

                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.margins: -2
                                        color: (win.activeSection === 3 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: caffeineToggle.color = theme.accent
                                        onExited: caffeineToggle.color = theme.accent
                                        onClicked: {
                                            var nextState = !root.caffeineActive;
                                            root.caffeineActive = nextState;
                                            Quickshell.execDetached([root.homeDir + "/.config/quickshell/brightness_popup/caffeine"]);
                                            // Refresh in the background to sync state
                                            root.triggerRefresh();
                                        }
                                    }
                                }

                                // Sleep/Inhibit status
                                Text {
                                    id: sleepToggle

                                    text: "Sleep: " + (root.caffeineActive ? "Off" : "On")
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    opacity: 0.6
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
