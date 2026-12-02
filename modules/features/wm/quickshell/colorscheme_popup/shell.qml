import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    property string currentWallpaperPath: ""
    property string currentThemeMode: ""
    property string currentThemeValue: ""
    property string colorschemeMode: "auto"
    property bool glassEnabled: true
    property bool waybarEnabled: true
    property bool wallpaperPaused: false
    property string widgetsMode: "default"
    property var wallpapers: []
    property var presets: []
    property string lastPresetsJson: ""

    // Keyboard navigation state
    property int wallpaperFocusIndex: 0
    property int presetFocusIndex: 0
    property string lastFocus: "preset"

    // Clamp focus indices when the underlying lists change underneath us
    onWallpapersChanged: {
        if (root.wallpaperFocusIndex >= root.wallpapers.length && root.wallpapers.length > 0)
            root.wallpaperFocusIndex = root.wallpapers.length - 1;
    }
    onPresetsChanged: {
        var maxPreset = root.presets.length;
        if (root.presetFocusIndex > maxPreset)
            root.presetFocusIndex = maxPreset;
    }

    signal requestClose

    function applyWallpaper(path) {
        if (path === "")
            return;
        root.currentWallpaperPath = path;
        root.currentThemeMode = "wallpaper";
        Quickshell.execDetached([root.homeDir + "/doty/modules/scripts/set_wallpaper", "--commit", path, root.colorschemeMode]);
    }

    function getWallpaperThumb(path) {
        if (path === "")
            return "";
        var isVideo = path.endsWith(".mp4") || path.endsWith(".webm");
        if (!isVideo)
            return path;

        for (var i = 0; i < root.wallpapers.length; i++) {
            if (root.wallpapers[i].path === path) {
                return root.wallpapers[i].thumb;
            }
        }
        return "";
    }

    Theme {
        id: theme
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        target: "colorscheme_popup"
    }

    // File watchers
    FileView {
        id: lastWallpaperWatcher

        path: "file://" + root.homeDir + "/.cache/last_wallpaper"
        watchChanges: true
        onLoaded: {
            root.currentWallpaperPath = lastWallpaperWatcher.text().trim();
        }
        onFileChanged: reload()
    }

    FileView {
        id: lastThemeWatcher

        path: "file://" + root.homeDir + "/.cache/quickshell/last_theme"
        watchChanges: true
        onLoaded: {
            var val = lastThemeWatcher.text().trim();
            var parts = val.split(" ");
            if (parts.length >= 2) {
                root.currentThemeMode = parts[0];
                root.currentThemeValue = parts.slice(1).join(" ");
            }
        }
        onFileChanged: reload()
    }

    FileView {
        id: glassWatcher

        path: "file:///tmp/quickshell_glass_state"
        watchChanges: true
        onLoaded: {
            root.glassEnabled = (glassWatcher.text().trim() !== "false");
        }
        onFileChanged: reload()
    }

    FileView {
        id: widgetsConfigWatcher

        path: "file:///tmp/quickshell_widgets_config"
        watchChanges: true
        onLoaded: {
            root.widgetsMode = widgetsConfigWatcher.text().trim();
        }
        onFileChanged: reload()
    }

    FileView {
        id: waybarStateWatcher

        path: "file:///tmp/quickshell_waybar_state"
        watchChanges: true
        onLoaded: {
            root.waybarEnabled = (waybarStateWatcher.text().trim() !== "false");
        }
        onFileChanged: reload()
    }

    FileView {
        id: wallpaperPauseWatcher

        path: "file://" + root.homeDir + "/.cache/quickshell/live_wallpaper_paused"
        watchChanges: true
        onLoaded: {
            root.wallpaperPaused = (wallpaperPauseWatcher.text().trim() === "true");
        }
        onFileChanged: reload()
    }

    FileView {
        id: colorschemeModeWatcher

        path: "file://" + root.homeDir + "/.cache/quickshell/colorscheme_mode"
        watchChanges: true
        onLoaded: {
            var val = colorschemeModeWatcher.text().trim();
            if (val === "light" || val === "dark") {
                root.colorschemeMode = val;
            } else {
                root.colorschemeMode = "auto";
            }
        }
        onFileChanged: reload()
    }

    function setColorschemeMode(mode) {
        root.colorschemeMode = mode;
        if (root.currentThemeMode === "wallpaper" && root.currentWallpaperPath !== "") {
            Quickshell.execDetached([root.homeDir + "/doty/modules/scripts/theme_switcher", "wallpaper", root.currentWallpaperPath, mode]);
        } else {
            Quickshell.execDetached(["sh", "-c", "mkdir -p " + root.homeDir + "/.cache/quickshell && printf %s \"" + mode + "\" > " + root.homeDir + "/.cache/quickshell/colorscheme_mode"]);
        }
    }

    // Watch presets dir for add/remove (directory mtime changes when entries change)
    FileView {
        id: presetsDirWatcher

        path: "file://" + root.homeDir + "/doty/wabi/presets"
        watchChanges: true
        onFileChanged: presetsLister.running = true
        onLoaded: presetsLister.running = true
    }

    // Run lister immediately when popup finishes loading (no delay on open).
    Component.onCompleted: presetsLister.running = true

    // Wallpaper thumb process (existing)
    Process {
        id: scanProc

        command: [root.homeDir + "/.config/quickshell/wallpaper_switcher/wallpaper_thumb_watcher", "--print"]
        running: true

        stdout: StdioCollector {
            onStreamFinished: {
                var lines = this.text.split("\n");
                var list = [];
                for (var i = 0; i < lines.length; i++) {
                    var line = lines[i];
                    if (line.length > 0) {
                        var parts = line.split("\t");
                        if (parts.length >= 2)
                            list.push({
                                "path": parts[0],
                                "thumb": parts[1]
                            });
                    }
                }
                root.wallpapers = list;
            }
        }
    }

    // Presets list process
    Process {
        id: presetsLister

        command: [root.homeDir + "/doty/modules/scripts/presets_lister"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                // Skip reassignment if the data hasn't changed — avoids Repeater rebuilds.
                if (this.text === root.lastPresetsJson)
                    return;
                root.lastPresetsJson = this.text;
                try {
                    var parsed = JSON.parse(this.text);
                    if (Array.isArray(parsed)) {
                        root.presets = parsed;
                    }
                } catch (e) {
                    console.warn("presets_lister parse error:", e);
                }
            }
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: 240
                readonly property int cardHeight: mainLayout.implicitHeight + 20
                property real animSlideX: -240
                property real animSlideY: -360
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
                Component.onCompleted: {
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
                        from: 0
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

                // Full-bar seam lines extending from popup corners along the bar edge
                Rectangle {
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
                    y: theme.floatingMode ? 1 : Math.round((parent.height - win.cardHeight) / 2)
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Rectangle {
                        x: theme.floatingMode ? 0 : (win.animSlideX - 1)
                        y: theme.floatingMode ? (win.animSlideY - 1) : 0
                        width: parent.width + (theme.floatingMode ? 0 : 1)
                        height: parent.height + (theme.floatingMode ? 1 : 0)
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
                                return;
                            }
                            if (event.key === Qt.Key_Right || event.key === Qt.Key_L) {
                                if (wallpaperTimeline.count > 0) {
                                    root.wallpaperFocusIndex = Math.min(root.wallpaperFocusIndex + 1, wallpaperTimeline.count - 1);
                                    root.lastFocus = "wallpaper";
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Left || event.key === Qt.Key_H) {
                                if (wallpaperTimeline.count > 0) {
                                    root.wallpaperFocusIndex = Math.max(root.wallpaperFocusIndex - 1, 0);
                                    root.lastFocus = "wallpaper";
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down || event.key === Qt.Key_J) {
                                var maxPreset = root.presets.length;
                                if (maxPreset >= 0) {
                                    root.presetFocusIndex = Math.min(root.presetFocusIndex + 1, maxPreset);
                                    root.lastFocus = "preset";
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up || event.key === Qt.Key_K) {
                                if (root.presets.length >= 0) {
                                    root.presetFocusIndex = Math.max(root.presetFocusIndex - 1, 0);
                                    root.lastFocus = "preset";
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                if (root.lastFocus === "wallpaper" && wallpaperTimeline.count > 0) {
                                    var wp = wallpaperTimeline.model[root.wallpaperFocusIndex];
                                    if (wp) {
                                        root.applyWallpaper(wp.path);
                                        win.closePopup();
                                    }
                                } else if (root.lastFocus === "preset") {
                                    if (root.presetFocusIndex === 0) {
                                        if (root.currentWallpaperPath !== "") {
                                            root.applyWallpaper(root.currentWallpaperPath);
                                            win.closePopup();
                                        }
                                    } else {
                                        var p = root.presets[root.presetFocusIndex - 1];
                                        if (p) {
                                            Quickshell.execDetached([root.homeDir + "/doty/modules/scripts/theme_switcher", "preset", p.name]);
                                            win.closePopup();
                                        }
                                    }
                                }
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
                            spacing: 12

                            // --- SECTION 1: ACTIVE WALLPAPER + COLOR PREVIEW ---
                            Column {
                                width: parent.width
                                spacing: 4

                                Text {
                                    text: "Current Wallpaper"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    opacity: 0.5
                                    renderType: Text.NativeRendering
                                }

                                Rectangle {
                                    width: parent.width
                                    height: 60
                                    color: theme.bg_dark
                                    border.width: 1
                                    border.color: (root.currentThemeMode === "wallpaper") ? theme.accent : theme.bg_light
                                    clip: true

                                    Image {
                                        anchors.fill: parent
                                        source: (root.currentWallpaperPath !== "" && root.getWallpaperThumb(root.currentWallpaperPath) !== "") ? ("file://" + root.getWallpaperThumb(root.currentWallpaperPath)) : ""
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                    }

                                    Rectangle {
                                        anchors.bottom: parent.bottom
                                        width: parent.width
                                        height: 28
                                        border.width: 0

                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 6
                                            anchors.rightMargin: 6
                                            spacing: 8

                                            Text {
                                                text: {
                                                    if (root.currentWallpaperPath === "")
                                                        return "No Wallpaper";

                                                    var parts = root.currentWallpaperPath.split("/");
                                                    return parts[parts.length - 1].replace(/\.[^/.]+$/, "");
                                                }
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                font.bold: true
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                                width: parent.width - 76
                                            }

                                            Row {
                                                spacing: 4
                                                anchors.verticalCenter: parent.verticalCenter
                                                anchors.right: parent.right

                                                Repeater {
                                                    model: [theme.bg, theme.bg_light, theme.fg, theme.accent, theme.secondary, theme.tertiary]

                                                    delegate: Rectangle {
                                                        width: 8
                                                        height: 8
                                                        color: modelData
                                                    }
                                                }
                                            }
                                        }

                                        gradient: Gradient {

                                            GradientStop {
                                                position: 0
                                                color: "transparent"
                                            }

                                            GradientStop {
                                                position: 1
                                                color: Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0.85)
                                            }
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: {
                                            if (root.currentWallpaperPath !== "") {
                                                root.applyWallpaper(root.currentWallpaperPath);
                                                win.closePopup();
                                            }
                                        }
                                    }
                                }
                            }

                            // --- SECTION 1B: WALLPAPER GENERATION MODE ---
                            Column {
                                width: parent.width
                                spacing: 6

                                Text {
                                    text: "Theme Generation Mode"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    opacity: 0.5
                                    renderType: Text.NativeRendering
                                }

                                Row {
                                    width: parent.width
                                    spacing: 4

                                    Repeater {
                                        model: [
                                            {
                                                mode: "auto",
                                                label: "Auto",
                                                icon: "󰚌"
                                            },
                                            {
                                                mode: "dark",
                                                label: "Dark",
                                                icon: ""
                                            },
                                            {
                                                mode: "light",
                                                label: "Light",
                                                icon: ""
                                            }
                                        ]

                                        delegate: MouseArea {
                                            width: (parent.width - 8) / 3
                                            height: 16
                                            onClicked: {
                                                root.setColorschemeMode(modelData.mode);
                                            }

                                            Rectangle {
                                                anchors.fill: parent
                                                color: (root.colorschemeMode === modelData.mode) ? theme.accent : theme.bg_dark
                                                border.color: theme.accent
                                                border.width: 1
                                                radius: 0

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: modelData.icon + " " + modelData.label
                                                    color: (root.colorschemeMode === modelData.mode) ? theme.bg : theme.fg
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 7
                                                    font.bold: true
                                                    renderType: Text.NativeRendering
                                                }
                                            }
                                        }
                                    }
                                }

                                Text {
                                    text: "Active Colors"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    opacity: 0.5
                                    renderType: Text.NativeRendering
                                    topPadding: 4
                                }

                                Grid {
                                    width: parent.width
                                    columns: 4
                                    spacing: 4

                                    Repeater {
                                        model: [
                                            {
                                                name: "bg",
                                                color: theme.bg
                                            },
                                            {
                                                name: "bg_dark",
                                                color: theme.bg_dark
                                            },
                                            {
                                                name: "bg_light",
                                                color: theme.bg_light
                                            },
                                            {
                                                name: "fg",
                                                color: theme.fg
                                            },
                                            {
                                                name: "fg_light",
                                                color: theme.fg_light
                                            },
                                            {
                                                name: "accent",
                                                color: theme.accent
                                            },
                                            {
                                                name: "secondary",
                                                color: theme.secondary
                                            },
                                            {
                                                name: "tertiary",
                                                color: theme.tertiary
                                            }
                                        ]

                                        delegate: Rectangle {
                                            width: (parent.width - 12) / 4
                                            height: 18
                                            color: modelData.color
                                            border.color: theme.accent
                                            border.width: 1

                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData.name
                                                color: {
                                                    var c = modelData.color;
                                                    var l = 0.299 * c.r + 0.587 * c.g + 0.114 * c.b;
                                                    return (l > 0.5) ? "#000000" : "#ffffff";
                                                }
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 6
                                                font.bold: true
                                                renderType: Text.NativeRendering
                                            }
                                        }
                                    }
                                }
                            }

                            // --- SECTION 2: WALLPAPER TIMELINE ---
                            Column {
                                width: parent.width
                                spacing: 4

                                Text {
                                    text: "Wallpapers (" + wallpaperTimeline.count + ")"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    opacity: 0.5
                                    renderType: Text.NativeRendering
                                }

                                Rectangle {
                                    width: parent.width
                                    height: 32
                                    radius: 4
                                    clip: true

                                    gradient: Gradient {
                                        orientation: Gradient.Horizontal
                                        GradientStop {
                                            position: 0.0
                                            color: Qt.rgba(theme.bg_dark.r, theme.bg_dark.g, theme.bg_dark.b, 0.55)
                                        }
                                        GradientStop {
                                            position: 0.5
                                            color: Qt.rgba(theme.bg_light.r, theme.bg_light.g, theme.bg_light.b, 0.2)
                                        }
                                        GradientStop {
                                            position: 1.0
                                            color: Qt.rgba(theme.bg_dark.r, theme.bg_dark.g, theme.bg_dark.b, 0.55)
                                        }
                                    }

                                    Row {
                                        anchors.fill: parent
                                        spacing: 4

                                        Rectangle {
                                            width: 12
                                            height: 32
                                            color: leftBtnMouse.containsMouse ? theme.bg_light : "transparent"
                                            radius: 2
                                            Text {
                                                anchors.centerIn: parent
                                                text: ""
                                                color: leftBtnMouse.containsMouse ? theme.accent : theme.fg_light
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 10
                                                renderType: Text.NativeRendering
                                            }
                                            MouseArea {
                                                id: leftBtnMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: {
                                                    wallpaperTimeline.contentX = Math.max(0, wallpaperTimeline.contentX - 100);
                                                }
                                            }
                                        }

                                        ListView {
                                            id: wallpaperTimeline

                                            width: parent.width - 32
                                            height: 32
                                            orientation: ListView.Horizontal
                                            spacing: 6
                                            clip: true
                                            model: root.wallpapers.filter(function (wp) {
                                                return wp.path !== root.currentWallpaperPath;
                                            })

                                            Behavior on contentX {
                                                NumberAnimation {
                                                    duration: 180
                                                    easing.type: Easing.OutQuad
                                                }
                                            }

                                            delegate: Rectangle {
                                                required property int index
                                                required property var modelData
                                                width: 32
                                                height: 32
                                                color: "transparent"
                                                border.width: (root.wallpaperFocusIndex === index) ? 2 : 1
                                                border.color: (root.wallpaperFocusIndex === index || root.currentWallpaperPath === modelData.path) ? theme.accent : theme.bg_light
                                                clip: true
                                                opacity: (root.currentWallpaperPath === modelData.path || hoverMouseArea.containsMouse || root.wallpaperFocusIndex === index) ? 1.0 : 0.7

                                                Behavior on opacity {
                                                    NumberAnimation {
                                                        duration: 150
                                                    }
                                                }

                                                Image {
                                                    anchors.fill: parent
                                                    source: "file://" + modelData.thumb
                                                    fillMode: Image.PreserveAspectCrop
                                                    asynchronous: true
                                                }

                                                // Animated Video Indicator on Top Right
                                                Rectangle {
                                                    width: 8
                                                    height: 8
                                                    radius: 4
                                                    color: theme.bg
                                                    opacity: 0.85
                                                    anchors.right: parent.right
                                                    anchors.top: parent.top
                                                    anchors.margins: 1
                                                    z: 3
                                                    visible: modelData.path.endsWith(".mp4") || modelData.path.endsWith(".webm")

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "" // Nerd Font video camera icon
                                                        color: theme.accent
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 5
                                                    }
                                                }

                                                // Animated Video Indicator on Top Right (Tiny Square version)
                                                Rectangle {
                                                    width: 8
                                                    height: 8
                                                    radius: 4
                                                    color: theme.bg
                                                    opacity: 0.85
                                                    anchors.right: parent.right
                                                    anchors.top: parent.top
                                                    anchors.margins: 1
                                                    z: 3
                                                    visible: modelData.path.endsWith(".mp4") || modelData.path.endsWith(".webm")

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "" // Nerd Font video camera icon
                                                        color: theme.accent
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 5
                                                    }
                                                }

                                                Rectangle {
                                                    id: hoverOverlay

                                                    anchors.fill: parent
                                                    color: Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0.75)
                                                    visible: hoverMouseArea.containsMouse

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "󰸉"
                                                        color: theme.accent
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 10
                                                        renderType: Text.NativeRendering
                                                    }
                                                }

                                                MouseArea {
                                                    id: hoverMouseArea

                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    onClicked: {
                                                        root.wallpaperFocusIndex = index;
                                                        root.lastFocus = "wallpaper";
                                                        root.applyWallpaper(modelData.path);
                                                        win.closePopup();
                                                    }
                                                }
                                            }
                                        }

                                        Rectangle {
                                            width: 12
                                            height: 32
                                            color: rightBtnMouse.containsMouse ? theme.bg_light : "transparent"
                                            radius: 2
                                            Text {
                                                anchors.centerIn: parent
                                                text: ""
                                                color: rightBtnMouse.containsMouse ? theme.accent : theme.fg_light
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 10
                                                renderType: Text.NativeRendering
                                            }
                                            MouseArea {
                                                id: rightBtnMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: {
                                                    wallpaperTimeline.contentX = Math.min(wallpaperTimeline.contentWidth - wallpaperTimeline.width, wallpaperTimeline.contentX + 100);
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // --- SECTION 3: PRESETS ---
                            Column {
                                width: parent.width
                                spacing: 6

                                Text {
                                    text: "Presets (" + (root.presets.length + 1) + ")"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    opacity: 0.5
                                    renderType: Text.NativeRendering
                                }

                                Item {
                                    width: parent.width
                                    height: Math.min(168, (root.presets.length + 1) * 14)

                                    ListView {
                                        id: presetListView
                                        anchors.fill: parent
                                        anchors.rightMargin: scrollbar.visible ? 4 : 0
                                        clip: true
                                        model: root.presets
                                        boundsBehavior: Flickable.StopAtBounds

                                        Connections {
                                            target: root
                                            function onPresetFocusIndexChanged() {
                                                if (root.presetFocusIndex === 0) {
                                                    presetListView.positionViewAtIndex(0, ListView.Beginning);
                                                } else {
                                                    presetListView.positionViewAtIndex(root.presetFocusIndex - 1, ListView.Contain);
                                                }
                                            }
                                        }

                                        header: PresetRow {
                                            width: presetListView.width
                                            rowName: "Auto"
                                            rowActive: (root.currentThemeMode === "wallpaper")
                                            rowFocused: (root.presetFocusIndex === 0)
                                            dotColors: [theme.bg, theme.bg_light, theme.fg, theme.accent, theme.secondary, theme.tertiary]
                                            onTriggered: {
                                                root.presetFocusIndex = 0;
                                                root.lastFocus = "preset";
                                                root.currentThemeMode = "wallpaper";
                                                if (root.currentWallpaperPath !== "") {
                                                    root.applyWallpaper(root.currentWallpaperPath);
                                                    win.closePopup();
                                                }
                                            }
                                        }

                                        delegate: PresetRow {
                                            required property var modelData
                                            required property int index
                                            width: presetListView.width
                                            rowName: modelData.name
                                            rowActive: (root.currentThemeMode === "preset" && root.currentThemeValue === modelData.name)
                                            rowFocused: (root.presetFocusIndex === index + 1)
                                            dotColors: [modelData.colors.surface, modelData.colors.surface_variant, modelData.colors.on_surface, modelData.colors.primary, modelData.colors.secondary, modelData.colors.tertiary]
                                            onTriggered: {
                                                root.presetFocusIndex = index + 1;
                                                root.lastFocus = "preset";
                                                root.currentThemeMode = "preset";
                                                root.currentThemeValue = modelData.name;
                                                Quickshell.execDetached([root.homeDir + "/doty/modules/scripts/theme_switcher", "preset", modelData.name]);
                                                win.closePopup();
                                            }
                                        }
                                    }

                                    Rectangle {
                                        id: scrollbar
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        anchors.bottom: parent.bottom
                                        width: 1
                                        color: "transparent"
                                        visible: presetListView.contentHeight > presetListView.height

                                        Rectangle {
                                            width: parent.width
                                            height: Math.max(10, (presetListView.height / presetListView.contentHeight) * presetListView.height)
                                            y: (presetListView.contentY / presetListView.contentHeight) * presetListView.height
                                            color: theme.accent
                                            opacity: 0.6
                                            radius: 0.5
                                        }
                                    }

                                    // Empty state hint
                                    Text {
                                        visible: root.presets.length === 0
                                        text: "(no .toml presets found)"
                                        color: theme.fg_light
                                        opacity: 0.5
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 7
                                        font.italic: true
                                        renderType: Text.NativeRendering
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        topPadding: 4
                                    }
                                }
                            }

                            // --- SECTION 4: GLASS BLUR TOGGLE ---
                            Column {
                                width: parent.width
                                spacing: 6

                                Text {
                                    text: "More Options"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    opacity: 0.5
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    width: parent.width
                                    height: 14
                                    onClicked: {
                                        Quickshell.execDetached(["theme_switcher", "--toggle-glass"]);
                                    }

                                    Row {
                                        anchors.fill: parent
                                        spacing: 8

                                        Text {
                                            text: "Glass Blur Mode"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: false
                                            renderType: Text.NativeRendering
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: parent.width - 36
                                        }

                                        Rectangle {
                                            width: 28
                                            height: 12
                                            color: root.glassEnabled ? theme.accent : theme.bg_light
                                            border.color: theme.accent
                                            border.width: 1
                                            anchors.verticalCenter: parent.verticalCenter

                                            Rectangle {
                                                width: 8
                                                height: 8
                                                color: root.glassEnabled ? theme.bg : theme.accent
                                                anchors.verticalCenter: parent.verticalCenter
                                                x: root.glassEnabled ? 18 : 2

                                                Behavior on x {
                                                    NumberAnimation {
                                                        duration: 150
                                                        easing.type: Easing.OutQuad
                                                    }
                                                }
                                            }

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 150
                                                }
                                            }
                                        }
                                    }
                                }

                                MouseArea {
                                    width: parent.width
                                    height: 14
                                    onClicked: {
                                        Quickshell.execDetached([root.homeDir + "/.config/quickshell/bar/bar_toggle"]);
                                    }

                                    Row {
                                        anchors.fill: parent
                                        spacing: 8

                                        Text {
                                            text: "Status Bar"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: false
                                            renderType: Text.NativeRendering
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: parent.width - 36
                                        }

                                        Rectangle {
                                            width: 28
                                            height: 12
                                            color: root.waybarEnabled ? theme.accent : theme.bg_light
                                            border.color: theme.accent
                                            border.width: 1
                                            anchors.verticalCenter: parent.verticalCenter
                                            radius: 0

                                            Rectangle {
                                                width: 8
                                                height: 8
                                                color: root.waybarEnabled ? theme.bg : theme.accent
                                                anchors.verticalCenter: parent.verticalCenter
                                                x: root.waybarEnabled ? 18 : 2

                                                Behavior on x {
                                                    NumberAnimation {
                                                        duration: 150
                                                        easing.type: Easing.OutQuad
                                                    }
                                                }
                                            }

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 150
                                                }
                                            }
                                        }
                                    }
                                }

                                MouseArea {
                                    width: parent.width
                                    height: 14
                                    enabled: root.currentWallpaperPath.endsWith(".mp4") || root.currentWallpaperPath.endsWith(".webm")
                                    opacity: enabled ? 1.0 : 0.4
                                    onClicked: {
                                        Quickshell.execDetached([root.homeDir + "/doty/modules/scripts/toggle_wallpaper_pause"]);
                                    }

                                    Row {
                                        anchors.fill: parent
                                        spacing: 8

                                        Text {
                                            text: "Pause Live Wallpaper"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: false
                                            renderType: Text.NativeRendering
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: parent.width - 36
                                        }

                                        Rectangle {
                                            width: 28
                                            height: 12
                                            color: root.wallpaperPaused ? theme.accent : theme.bg_light
                                            border.color: theme.accent
                                            border.width: 1
                                            anchors.verticalCenter: parent.verticalCenter
                                            radius: 0

                                            Rectangle {
                                                width: 8
                                                height: 8
                                                color: root.wallpaperPaused ? theme.bg : theme.accent
                                                anchors.verticalCenter: parent.verticalCenter
                                                x: root.wallpaperPaused ? 18 : 2

                                                Behavior on x {
                                                    NumberAnimation {
                                                        duration: 150
                                                        easing.type: Easing.OutQuad
                                                    }
                                                }
                                            }

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 150
                                                }
                                            }
                                        }
                                    }
                                }

                                // --- SECTION 5: DESKTOP WIDGETS ---
                                Column {
                                    width: parent.width
                                    spacing: 4

                                    Text {
                                        text: "Desktop Widgets"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        font.bold: true
                                        opacity: 0.5
                                        renderType: Text.NativeRendering
                                    }

                                    Row {
                                        width: parent.width
                                        height: 16
                                        spacing: 3

                                        // Button 1: Auto / Default
                                        Rectangle {
                                            width: (parent.width - 12) / 5
                                            height: parent.height
                                            color: root.widgetsMode === "default" || root.widgetsMode === "" ? theme.accent : (autoBtnMouse.containsMouse ? theme.bg_light : theme.bg_dark)
                                            border.color: theme.accent
                                            border.width: root.widgetsMode === "default" || root.widgetsMode === "" || autoBtnMouse.containsMouse ? 1 : 0
                                            radius: 0

                                            Text {
                                                anchors.centerIn: parent
                                                text: "Auto"
                                                color: root.widgetsMode === "default" || root.widgetsMode === "" ? theme.bg : (autoBtnMouse.containsMouse ? theme.accent : theme.fg_light)
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                font.bold: root.widgetsMode === "default" || root.widgetsMode === ""
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: autoBtnMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: {
                                                    Quickshell.execDetached([root.homeDir + "/.config/quickshell/bar/toggle_widgets", "--set-mode", "default"]);
                                                }
                                            }
                                        }

                                        // Button 2: Both
                                        Rectangle {
                                            width: (parent.width - 12) / 5
                                            height: parent.height
                                            color: root.widgetsMode === "both" ? theme.accent : (bothBtnMouse.containsMouse ? theme.bg_light : theme.bg_dark)
                                            border.color: theme.accent
                                            border.width: root.widgetsMode === "both" || bothBtnMouse.containsMouse ? 1 : 0
                                            radius: 0

                                            Text {
                                                anchors.centerIn: parent
                                                text: "Both"
                                                color: root.widgetsMode === "both" ? theme.bg : (bothBtnMouse.containsMouse ? theme.accent : theme.fg_light)
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                font.bold: root.widgetsMode === "both"
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: bothBtnMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: {
                                                    Quickshell.execDetached([root.homeDir + "/.config/quickshell/bar/toggle_widgets", "--set-mode", "both"]);
                                                }
                                            }
                                        }

                                        // Button 3: GH (GitHub)
                                        Rectangle {
                                            width: (parent.width - 12) / 5
                                            height: parent.height
                                            color: root.widgetsMode === "github" ? theme.accent : (ghBtnMouse.containsMouse ? theme.bg_light : theme.bg_dark)
                                            border.color: theme.accent
                                            border.width: root.widgetsMode === "github" || ghBtnMouse.containsMouse ? 1 : 0
                                            radius: 0

                                            Text {
                                                anchors.centerIn: parent
                                                text: "GH"
                                                color: root.widgetsMode === "github" ? theme.bg : (ghBtnMouse.containsMouse ? theme.accent : theme.fg_light)
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                font.bold: root.widgetsMode === "github"
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: ghBtnMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: {
                                                    Quickshell.execDetached([root.homeDir + "/.config/quickshell/bar/toggle_widgets", "--set-mode", "github"]);
                                                }
                                            }
                                        }

                                        // Button 4: WS (Workspace)
                                        Rectangle {
                                            width: (parent.width - 12) / 5
                                            height: parent.height
                                            color: root.widgetsMode === "workspace" ? theme.accent : (wsBtnMouse.containsMouse ? theme.bg_light : theme.bg_dark)
                                            border.color: theme.accent
                                            border.width: root.widgetsMode === "workspace" || wsBtnMouse.containsMouse ? 1 : 0
                                            radius: 0

                                            Text {
                                                anchors.centerIn: parent
                                                text: "WS"
                                                color: root.widgetsMode === "workspace" ? theme.bg : (wsBtnMouse.containsMouse ? theme.accent : theme.fg_light)
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                font.bold: root.widgetsMode === "workspace"
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: wsBtnMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: {
                                                    Quickshell.execDetached([root.homeDir + "/.config/quickshell/bar/toggle_widgets", "--set-mode", "workspace"]);
                                                }
                                            }
                                        }

                                        // Button 5: None
                                        Rectangle {
                                            width: (parent.width - 12) / 5
                                            height: parent.height
                                            color: root.widgetsMode === "none" ? theme.accent : (noneBtnMouse.containsMouse ? theme.bg_light : theme.bg_dark)
                                            border.color: theme.accent
                                            border.width: root.widgetsMode === "none" || noneBtnMouse.containsMouse ? 1 : 0
                                            radius: 0

                                            Text {
                                                anchors.centerIn: parent
                                                text: "None"
                                                color: root.widgetsMode === "none" ? theme.bg : (noneBtnMouse.containsMouse ? theme.accent : theme.fg_light)
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                font.bold: root.widgetsMode === "none"
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: noneBtnMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: {
                                                    Quickshell.execDetached([root.homeDir + "/.config/quickshell/bar/toggle_widgets", "--set-mode", "none"]);
                                                }
                                            }
                                        }
                                    }
                                }

                                Row {
                                    width: parent.width
                                    height: 16
                                    spacing: 6

                                    // Button 1: Wallpaper Switcher
                                    Rectangle {
                                        width: (parent.width - 12) / 3
                                        height: parent.height
                                        color: wpBtnMouse.containsMouse ? theme.bg_light : theme.bg_dark
                                        border.color: theme.accent
                                        border.width: wpBtnMouse.containsMouse ? 1 : 0
                                        radius: 2

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰸉 Switcher"
                                            color: wpBtnMouse.containsMouse ? theme.accent : theme.fg_light
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 7
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            id: wpBtnMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onClicked: {
                                                Quickshell.execDetached(["quickshell", "--config", "wallpaper_switcher"]);
                                                win.closePopup();
                                            }
                                        }
                                    }

                                    // Button 2: Brightness
                                    Rectangle {
                                        width: (parent.width - 12) / 3
                                        height: parent.height
                                        color: brBtnMouse.containsMouse ? theme.bg_light : theme.bg_dark
                                        border.color: theme.accent
                                        border.width: brBtnMouse.containsMouse ? 1 : 0
                                        radius: 2

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰃠 Brightness"
                                            color: brBtnMouse.containsMouse ? theme.accent : theme.fg_light
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 7
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            id: brBtnMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onClicked: {
                                                Quickshell.execDetached(["quickshell", "--config", "brightness_popup"]);
                                                win.closePopup();
                                            }
                                        }
                                    }

                                    // Button 3: Notifications
                                    Rectangle {
                                        width: (parent.width - 12) / 3
                                        height: parent.height
                                        color: ntBtnMouse.containsMouse ? theme.bg_light : theme.bg_dark
                                        border.color: theme.accent
                                        border.width: ntBtnMouse.containsMouse ? 1 : 0
                                        radius: 2

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰂚 Notifs"
                                            color: ntBtnMouse.containsMouse ? theme.accent : theme.fg_light
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 7
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            id: ntBtnMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onClicked: {
                                                Quickshell.execDetached(["quickshell", "--config", "notif_popup"]);
                                                win.closePopup();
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
