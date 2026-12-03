pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import "connectivity" as Panel

Panel.Popup {
    id: root

    ipcTarget: "colorscheme_popup"
    centerVertical: true

    property string homeDir: Quickshell.env("HOME")
    property string currentWallpaperPath: ""
    property string currentThemeMode: ""
    property string currentThemeValue: ""
    property string colorschemeMode: "auto"
    property string barBgMode: ""
    property bool glassEnabled: true
    property bool waybarEnabled: true
    property bool wallpaperPaused: false
    property string widgetsMode: "default"
    property var presets: []
    property string lastPresetsJson: ""

    readonly property bool isLiveWallpaper: currentWallpaperPath.endsWith(".mp4") || currentWallpaperPath.endsWith(".webm")
    readonly property string effectiveBarBgMode: (barBgMode === "opaque" || barBgMode === "glass" || barBgMode === "transparent") ? barBgMode : (glassEnabled ? "glass" : "opaque")
    readonly property string activeThemeSubtitle: {
        if (currentThemeMode === "preset" && currentThemeValue !== "")
            return "Preset · " + currentThemeValue;
        const modeName = colorschemeMode === "light" ? "Light" : colorschemeMode === "dark" ? "Dark" : "Auto";
        if (currentThemeMode === "wallpaper")
            return "Wallpaper · " + modeName;
        return modeName;
    }

    function applyWallpaperTheme() {
        if (currentWallpaperPath === "")
            return;
        currentThemeMode = "wallpaper";
        Quickshell.execDetached([homeDir + "/doty/modules/scripts/set_wallpaper", "--commit", currentWallpaperPath, colorschemeMode]);
        closeRequested();
    }

    function applyPreset(name) {
        currentThemeMode = "preset";
        currentThemeValue = name;
        Quickshell.execDetached([homeDir + "/doty/modules/scripts/theme_switcher", "preset", name]);
        closeRequested();
    }

    function setColorschemeMode(mode) {
        colorschemeMode = mode;
        if (currentThemeMode === "wallpaper" && currentWallpaperPath !== "") {
            Quickshell.execDetached([homeDir + "/doty/modules/scripts/theme_switcher", "wallpaper", currentWallpaperPath, mode]);
        } else {
            Quickshell.execDetached(["sh", "-c", "mkdir -p \"$1\" && printf %s \"$2\" > \"$1/colorscheme_mode\"", "cs-mode", homeDir + "/.cache/quickshell", mode]);
        }
    }

    function setBarBgMode(mode) {
        barBgMode = mode;
        Quickshell.execDetached(["sh", "-c", "mkdir -p \"$1\" && printf %s \"$2\" > \"$1/bar_bg_mode\"", "bar-bg-mode", homeDir + "/.cache/quickshell", mode]);
    }

    FileView {
        id: lastWallpaperWatcher
        path: "file://" + root.homeDir + "/.cache/last_wallpaper"
        watchChanges: true
        printErrors: false
        onLoaded: root.currentWallpaperPath = lastWallpaperWatcher.text().trim()
        onFileChanged: reload()
    }

    FileView {
        id: lastThemeWatcher
        path: "file://" + root.homeDir + "/.cache/quickshell/last_theme"
        watchChanges: true
        printErrors: false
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
        printErrors: false
        onLoaded: root.glassEnabled = (glassWatcher.text().trim() !== "false")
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

    FileView {
        id: widgetsConfigWatcher
        path: "file:///tmp/quickshell_widgets_config"
        watchChanges: true
        printErrors: false
        onLoaded: root.widgetsMode = widgetsConfigWatcher.text().trim()
        onFileChanged: reload()
    }

    FileView {
        id: waybarStateWatcher
        path: "file:///tmp/quickshell_waybar_state"
        watchChanges: true
        printErrors: false
        onLoaded: root.waybarEnabled = (waybarStateWatcher.text().trim() !== "false")
        onFileChanged: reload()
    }

    FileView {
        id: wallpaperPauseWatcher
        path: "file://" + root.homeDir + "/.cache/quickshell/live_wallpaper_paused"
        watchChanges: true
        printErrors: false
        onLoaded: root.wallpaperPaused = (wallpaperPauseWatcher.text().trim() === "true")
        onFileChanged: reload()
    }

    FileView {
        id: colorschemeModeWatcher
        path: "file://" + root.homeDir + "/.cache/quickshell/colorscheme_mode"
        watchChanges: true
        printErrors: false
        onLoaded: {
            var val = colorschemeModeWatcher.text().trim();
            if (val === "light" || val === "dark")
                root.colorschemeMode = val;
            else
                root.colorschemeMode = "auto";
        }
        onFileChanged: reload()
    }

    FileView {
        id: presetsDirWatcher
        path: "file://" + root.homeDir + "/doty/wabi/presets"
        watchChanges: true
        printErrors: false
        onFileChanged: presetsLister.running = true
        onLoaded: presetsLister.running = true
    }

    Component.onCompleted: presetsLister.running = true

    Process {
        id: presetsLister
        command: [root.homeDir + "/doty/modules/scripts/presets_lister"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                if (this.text === root.lastPresetsJson)
                    return;
                root.lastPresetsJson = this.text;
                try {
                    var parsed = JSON.parse(this.text);
                    if (Array.isArray(parsed))
                        root.presets = parsed;
                } catch (e) {
                    console.warn("presets_lister parse error:", e);
                }
            }
        }
    }

    panelContent: Component {
        ColumnLayout {
            spacing: 5

            // Header (inspired by Wi-Fi / Audio popups)
            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Panel.Caption {
                    text: "󰏘"
                    font.pixelSize: 12
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    spacing: 1

                    Panel.Caption {
                        text: "Color Scheme"
                        font.pixelSize: 9
                        font.bold: true
                    }

                    Panel.Caption {
                        Layout.fillWidth: true
                        text: root.activeThemeSubtitle
                        color: Panel.Colors.muted
                        elide: Text.ElideRight
                    }
                }

                Row {
                    spacing: 2

                    Repeater {
                        model: [Panel.Colors.bg_light, Panel.Colors.accent, Panel.Colors.secondary, Panel.Colors.tertiary]

                        delegate: Rectangle {
                            required property color modelData
                            width: 6
                            height: 6
                            color: modelData
                            border.width: 1
                            border.color: Panel.Colors.line
                        }
                    }
                }
            }

            // Theme generation mode
            Panel.Section {
                title: "Generation mode"

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 3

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

                        delegate: Panel.Control {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            text: modelData.icon + " " + modelData.label
                            selected: root.colorschemeMode === modelData.mode
                            onClicked: root.setColorschemeMode(modelData.mode)
                        }
                    }
                }
            }

            // Presets
            Panel.Section {
                title: "Presets (" + (root.presets.length + 1) + ")"

                Flickable {
                    id: presetsScroll
                    Layout.fillWidth: true
                    implicitHeight: Math.min(132, presetsContent.implicitHeight)
                    contentWidth: width
                    contentHeight: presetsContent.implicitHeight
                    flickableDirection: Flickable.VerticalFlick
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    readonly property Item focusedItem: Window.activeFocusItem
                    onFocusedItemChanged: {
                        if (!focusedItem)
                            return;
                        let parentItem = focusedItem.parent;
                        let inside = false;
                        while (parentItem) {
                            if (parentItem === presetsContent) {
                                inside = true;
                                break;
                            }
                            parentItem = parentItem.parent;
                        }
                        if (!inside)
                            return;
                        const y = focusedItem.mapToItem(presetsContent, 0, 0).y;
                        if (y < contentY)
                            contentY = Math.max(0, y);
                        else if (y + focusedItem.height > contentY + height)
                            contentY = Math.max(0, Math.min(contentHeight - height, y + focusedItem.height - height));
                    }

                    WheelHandler {
                        enabled: presetsScroll.contentHeight > presetsScroll.height + 1
                        onWheel: event => {
                            var maxY = Math.max(0, presetsScroll.contentHeight - presetsScroll.height);
                            presetsScroll.contentY = Math.max(0, Math.min(maxY, presetsScroll.contentY - event.angleDelta.y * 0.6));
                            event.accepted = true;
                        }
                    }

                    ScrollBar.vertical: ScrollBar {
                        id: presetsScrollBar
                        policy: presetsScroll.contentHeight > presetsScroll.height + 1 ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                        padding: 0
                        contentItem: Rectangle {
                            implicitWidth: 2
                            color: Panel.Colors.accent
                            opacity: 0.45
                        }
                    }

                    ColumnLayout {
                        id: presetsContent
                        width: presetsScroll.width - (presetsScrollBar.visible ? 5 : 0)
                        spacing: 2

                        PresetRow {
                            rowName: "Auto"
                            rowActive: root.currentThemeMode === "wallpaper"
                            dotColors: [Panel.Colors.bg, Panel.Colors.bg_light, Panel.Colors.fg, Panel.Colors.accent, Panel.Colors.secondary, Panel.Colors.tertiary]
                            onTriggered: root.applyWallpaperTheme()
                        }

                        Repeater {
                            model: root.presets

                            delegate: PresetRow {
                                required property var modelData
                                rowName: modelData.name
                                rowActive: root.currentThemeMode === "preset" && root.currentThemeValue === modelData.name
                                dotColors: [modelData.colors.surface, modelData.colors.surface_variant, modelData.colors.on_surface, modelData.colors.primary, modelData.colors.secondary, modelData.colors.tertiary]
                                onTriggered: root.applyPreset(modelData.name)
                            }
                        }

                        Panel.Caption {
                            visible: root.presets.length === 0
                            text: "No .toml presets found"
                            color: Panel.Colors.muted
                        }
                    }
                }
            }

            // Bar & options
            Panel.Section {
                title: "Options"

                Panel.Caption {
                    text: "Bar background"
                    color: Panel.Colors.muted
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 3

                    Repeater {
                        model: [
                            {
                                mode: "opaque",
                                label: "Opaque"
                            },
                            {
                                mode: "glass",
                                label: "Glass"
                            },
                            {
                                mode: "transparent",
                                label: "Transparent"
                            }
                        ]

                        delegate: Panel.Control {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            text: modelData.label
                            selected: root.effectiveBarBgMode === modelData.mode
                            onClicked: root.setBarBgMode(modelData.mode)
                        }
                    }
                }

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    text: "Glass blur"
                    detail: root.glassEnabled ? "On" : "Off"
                    selected: root.glassEnabled
                    onClicked: Quickshell.execDetached(["theme_switcher", "--toggle-glass"])
                }

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    text: "Status bar"
                    detail: root.waybarEnabled ? "Shown" : "Hidden"
                    selected: root.waybarEnabled
                    onClicked: Quickshell.execDetached([root.homeDir + "/.config/quickshell/bar/bar_toggle"])
                }

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    text: "Pause live wallpaper"
                    detail: root.wallpaperPaused ? "Paused" : "Playing"
                    selected: root.wallpaperPaused
                    enabled: root.isLiveWallpaper
                    onClicked: Quickshell.execDetached([root.homeDir + "/doty/modules/scripts/toggle_wallpaper_pause"])
                }

                Panel.Caption {
                    text: "Desktop widgets"
                    color: Panel.Colors.muted
                    Layout.topMargin: 2
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 3

                    Repeater {
                        model: [
                            {
                                mode: "default",
                                label: "Auto"
                            },
                            {
                                mode: "both",
                                label: "Both"
                            },
                            {
                                mode: "github",
                                label: "GH"
                            },
                            {
                                mode: "workspace",
                                label: "WS"
                            },
                            {
                                mode: "none",
                                label: "None"
                            }
                        ]

                        delegate: Panel.Control {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            text: modelData.label
                            selected: root.widgetsMode === modelData.mode || (modelData.mode === "default" && root.widgetsMode === "")
                            onClicked: Quickshell.execDetached([root.homeDir + "/.config/quickshell/bar/toggle_widgets", "--set-mode", modelData.mode])
                        }
                    }
                }
            }
        }
    }
}
