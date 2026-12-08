pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import "connectivity" as Panel
import "wallpaper_style" as WallpaperStyle

Panel.Popup {
    id: root

    ipcTarget: "colorscheme_popup"
    centerVertical: true

    property string homeDir: Quickshell.env("HOME")
    property string currentWallpaperPath: ""
    property var thumbByPath: ({})
    property string currentThemeMode: ""
    property string currentThemeValue: ""
    property string colorschemeMode: "auto"
    property string draftMode: ""
    property string editingSource: ""
    property string themeError: ""
    property string barBgMode: ""
    property bool glassEnabled: true
    property bool waybarEnabled: true
    property bool wallpaperPaused: false
    property string widgetsMode: "default"
    property var presets: []
    property string presetsStatus: "Loading presets…"
    property string cursorTheme: "capitaine-cursors"
    property string cursorError: ""
    readonly property string dotfilesDir: Quickshell.env("APOS_DOTFILES_DIR") || homeDir + "/apostrophe"
    readonly property string configDir: Quickshell.env("XDG_CONFIG_HOME") || homeDir + "/.config"
    holdWhileClosing: cursorSetter.running || themeSetter.running
    readonly property bool editingWallpaper: (editingSource || currentThemeMode || "wallpaper") !== "preset"

    readonly property bool isLiveWallpaper: currentWallpaperPath.endsWith(".mp4") || currentWallpaperPath.endsWith(".webm")
    readonly property string currentWallpaperName: {
        if (currentWallpaperPath === "")
            return "";
        const file = currentWallpaperPath.split("/").pop();
        return file.replace(/\.[^/.]+$/, "");
    }
    readonly property string currentThumbnailPath: thumbByPath[currentWallpaperPath] || (!isLiveWallpaper ? currentWallpaperPath : "")
    readonly property var savedStyle: wallpaperStyles.saved[currentWallpaperPath] || ({
            palette: "vanilla",
            strength: 65
        })
    readonly property bool styleChanged: wallpaperStyles.stateReady && (wallpaperStyles.selection.palette !== savedStyle.palette || wallpaperStyles.selection.strength !== savedStyle.strength)
    readonly property bool modeChanged: draftMode !== "" && draftMode !== colorschemeMode
    readonly property bool sourceChanged: currentThemeMode !== "" && currentThemeMode !== "wallpaper"
    readonly property bool hasPendingChanges: currentWallpaperPath !== "" && (styleChanged || modeChanged || sourceChanged)
    readonly property string effectiveMode: draftMode || colorschemeMode
    readonly property string effectiveBarBgMode: (barBgMode === "opaque" || barBgMode === "glass" || barBgMode === "transparent") ? barBgMode : (glassEnabled ? "glass" : "opaque")
    readonly property string activeThemeSubtitle: {
        if (currentThemeMode === "preset" && currentThemeValue !== "")
            return "Preset · " + currentThemeValue;
        const modeName = colorschemeMode === "light" ? "Light" : colorschemeMode === "dark" ? "Dark" : "Auto";
        if (currentThemeMode === "wallpaper") {
            const savedStyle = wallpaperStyles.saved[currentWallpaperPath];
            if (!savedStyle)
                return "Wallpaper · Vanilla · " + modeName;
            const family = wallpaperStyles.families.find(entry => entry.variants.includes(savedStyle.palette));
            const variant = wallpaperStyles.variantLabel(savedStyle.palette);
            const name = family && family.name !== variant ? family.name + " " + variant : variant;
            return "Wallpaper · " + name + " · " + savedStyle.strength + "% · " + modeName;
        }
        return modeName;
    }

    function applyWallpaperTheme() {
        if (currentWallpaperPath === "" || themeSetter.running || !wallpaperStyles.stateReady || !hasPendingChanges)
            return;
        themeError = "";
        themeSetter.command = [wallpaperStyles.helper, "--commit", currentWallpaperPath, effectiveMode].concat(wallpaperStyles.styleArguments());
        themeSetter.running = true;
    }

    function resetWallpaperDraft() {
        wallpaperStyles.clearDraft();
        draftMode = "";
    }

    function openWallpaperSwitcher() {
        Quickshell.execDetached(["sh", "-c", "quickshell -c wallpaper_switcher ipc call wallpaper_switcher close >/dev/null 2>&1 || exec quickshell --config wallpaper_switcher"]);
        root.closeRequested();
    }

    function applyPreset(name) {
        if (themeSetter.running)
            return;
        themeError = "";
        themeSetter.command = [dotfilesDir + "/modules/scripts/theme_switcher", "preset", name];
        themeSetter.running = true;
    }

    WallpaperStyle.WallpaperStyles {
        id: wallpaperStyles
        helper: root.homeDir + "/.config/quickshell/wallpaper_switcher/set_wallpaper"
        wallpaper: root.currentWallpaperPath
    }

    ThumbnailPreviews {
        id: stylePreviews
        helper: wallpaperStyles.helper
        thumbnail: root.currentThumbnailPath
        strength: wallpaperStyles.selection.strength
        palettes: root.editingWallpaper && root.currentThumbnailPath !== "" ? [wallpaperStyles.selection.palette] : []
    }

    Process {
        id: themeSetter
        stderr: StdioCollector {
            id: themeStderr
        }
        onExited: (code, status) => {
            if (code === 0 && status === 0) {
                wallpaperStyles.clearDraft();
                root.draftMode = "";
                root.editingSource = "";
                root.closeRequested();
            } else {
                const errors = themeStderr.text.trim().split("\n");
                root.themeError = errors[errors.length - 1] || "Could not apply the color scheme";
            }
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
        id: searchIndexWatcher
        path: "file://" + (Quickshell.env("WALLPAPER_THUMB_CACHE") || root.homeDir + "/.cache/quickshell/wallpaper_switcher/thumbs") + "/search_index.json"
        watchChanges: true
        printErrors: false
        onLoaded: {
            try {
                const entries = JSON.parse(searchIndexWatcher.text());
                const byPath = Object.create(null);
                if (Array.isArray(entries)) {
                    for (const entry of entries) {
                        if (entry && entry.path && entry.thumb)
                            byPath[entry.path] = entry.thumb;
                    }
                }
                root.thumbByPath = byPath;
            } catch (e) {
                root.thumbByPath = ({});
            }
        }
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
        id: cursorThemeState
        path: "file://" + root.configDir + "/apos/cursor-theme"
        watchChanges: true
        printErrors: false
        onLoaded: root.cursorTheme = cursorThemeState.text().trim() || "capitaine-cursors"
        onLoadFailed: root.cursorTheme = "capitaine-cursors"
        onFileChanged: reload()
    }

    Process {
        id: presetsLister
        command: [root.dotfilesDir + "/modules/scripts/presets_lister"]
        running: true

        stdout: StdioCollector {
            id: presetsOutput
        }
        stderr: StdioCollector {
            id: presetsError
        }
        onExited: (code, status) => {
            if (code === 0 && status === 0) {
                try {
                    root.presets = JSON.parse(presetsOutput.text);
                    root.presetsStatus = root.presets.length === 0 ? "No .toml presets found" : "";
                    return;
                } catch (error) {
                    console.warn("Could not parse presets:", error);
                }
            } else {
                console.warn("Could not list presets:", presetsError.text.trim());
            }
            root.presetsStatus = "Could not load presets";
        }
    }

    Process {
        id: cursorSetter
        property string selectedTheme: ""
        command: [root.dotfilesDir + "/modules/scripts/cursor_theme", selectedTheme]
        stderr: StdioCollector {
            id: cursorStderr
        }
        onExited: (code, status) => {
            if (code === 0 && status === 0) {
                root.cursorTheme = selectedTheme;
            } else {
                console.warn("Could not switch cursor:", cursorStderr.text.trim());
                root.cursorError = "Could not switch cursor";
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

            RowLayout {
                Layout.fillWidth: true
                spacing: 3

                Panel.Control {
                    Layout.fillWidth: true
                    text: "󰸉 Wallpaper"
                    selected: root.editingWallpaper
                    enabled: !themeSetter.running
                    onClicked: root.editingSource = "wallpaper"
                }

                Panel.Control {
                    Layout.fillWidth: true
                    text: "󰐱 Presets"
                    selected: !root.editingWallpaper
                    enabled: !themeSetter.running
                    onClicked: root.editingSource = "preset"
                }
            }

            Panel.Section {
                title: "Wallpaper style"
                visible: root.editingWallpaper
                enabled: root.currentWallpaperPath !== "" && wallpaperStyles.stateReady && !themeSetter.running
                headerAction: Component {
                    Panel.Control {
                        implicitHeight: 15
                        padding: 0
                        leftPadding: 5
                        rightPadding: 5
                        text: "󰹑 Browse"
                        Accessible.name: "Open wallpaper switcher"
                        onClicked: root.openWallpaperSwitcher()
                    }
                }

                Rectangle {
                    id: previewCard

                    Layout.fillWidth: true
                    implicitHeight: 92
                    visible: root.currentWallpaperPath !== ""
                    color: Panel.Colors.bg_dark
                    border.width: 1
                    border.color: root.styleChanged ? Panel.Colors.accent : Panel.Colors.line
                    clip: true

                    readonly property string gradedPath: stylePreviews.pathFor(wallpaperStyles.selection.palette)
                    readonly property string resolvedPath: gradedPath !== "" ? gradedPath : root.currentThumbnailPath
                    readonly property string styleLabel: {
                        if (!wallpaperStyles.styled)
                            return "Vanilla";
                        const family = wallpaperStyles.families[wallpaperStyles.familyIndex]?.name ?? "";
                        const variant = wallpaperStyles.variantLabel(wallpaperStyles.selection.palette);
                        const name = family && family !== variant ? (family + " · " + variant) : variant;
                        return name + " · " + wallpaperStyles.selection.strength + "%";
                    }

                    PreviewImage {
                        anchors.fill: parent
                        anchors.margins: 1
                        source: previewCard.resolvedPath !== "" ? ("file://" + previewCard.resolvedPath) : ""
                    }

                    Rectangle {
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.margins: 4
                        visible: root.hasPendingChanges
                        width: previewBadgeText.implicitWidth + 8
                        height: 13
                        color: Qt.rgba(Panel.Colors.bg.r, Panel.Colors.bg.g, Panel.Colors.bg.b, 0.85)
                        border.width: 1
                        border.color: Panel.Colors.accent

                        Panel.Caption {
                            id: previewBadgeText
                            anchors.centerIn: parent
                            text: root.styleChanged || root.modeChanged ? "Preview" : "Ready"
                            font.pixelSize: 7
                        }
                    }

                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 1
                        height: 18
                        color: Qt.rgba(Panel.Colors.bg.r, Panel.Colors.bg.g, Panel.Colors.bg.b, 0.80)

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 5
                            anchors.rightMargin: 5
                            spacing: 4

                            Panel.Caption {
                                Layout.fillWidth: true
                                text: root.currentWallpaperName
                                color: Panel.Colors.fg
                                elide: Text.ElideRight
                            }

                            Panel.Caption {
                                text: previewCard.styleLabel
                                color: Panel.Colors.accent
                                elide: Text.ElideRight
                            }
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.openWallpaperSwitcher()
                    }
                }

                WallpaperStyle.ChoiceRow {
                    Layout.fillWidth: true
                    icon: "󰉦"
                    label: "Family"
                    choice: wallpaperStyles.families[wallpaperStyles.familyIndex].name
                    foreground: Panel.Colors.fg
                    accent: Panel.Colors.accent
                    line: Panel.Colors.line
                    selectedFill: Panel.Colors.highlight
                    canStep: wallpaperStyles.families.length > 1
                    onStepped: direction => wallpaperStyles.stepFamily(direction)
                }

                WallpaperStyle.ChoiceRow {
                    Layout.fillWidth: true
                    visible: wallpaperStyles.styled
                    icon: "󰏘"
                    label: "Variant"
                    choice: wallpaperStyles.variantLabel(wallpaperStyles.selection.palette)
                    foreground: Panel.Colors.fg
                    accent: Panel.Colors.accent
                    line: Panel.Colors.line
                    selectedFill: Panel.Colors.highlight
                    canStep: wallpaperStyles.variants.length > 1
                    onStepped: direction => wallpaperStyles.stepVariant(direction)
                }

                WallpaperStyle.StrengthRow {
                    Layout.fillWidth: true
                    visible: wallpaperStyles.styled
                    icon: "󰃠"
                    strength: wallpaperStyles.selection.strength
                    foreground: Panel.Colors.fg
                    accent: Panel.Colors.accent
                    line: Panel.Colors.line
                    onStrengthMoved: value => wallpaperStyles.setStrength(value)
                }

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
                            selected: root.effectiveMode === modelData.mode
                            onClicked: root.draftMode = (modelData.mode === root.colorschemeMode ? "" : modelData.mode)
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 3
                    visible: root.hasPendingChanges

                    Panel.Control {
                        Layout.fillWidth: true
                        text: themeSetter.running ? "󰔟 Applying…" : (root.sourceChanged && !root.styleChanged && !root.modeChanged ? "󰄬 Use Wallpaper Theme" : "󰄬 Apply")
                        selected: true
                        onClicked: root.applyWallpaperTheme()
                    }

                    Panel.Control {
                        Layout.preferredWidth: 26
                        visible: root.styleChanged || root.modeChanged
                        text: "󰕌"
                        Accessible.name: "Reset pending style changes"
                        onClicked: root.resetWallpaperDraft()
                    }
                }
            }

            Panel.Section {
                title: "Fixed desktop presets"
                visible: !root.editingWallpaper
                enabled: !themeSetter.running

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
                            visible: root.presetsStatus !== ""
                            text: root.presetsStatus
                            color: Panel.Colors.muted
                        }
                    }
                }
            }

            Panel.Caption {
                Layout.fillWidth: true
                visible: root.themeError !== "" || (root.editingWallpaper && wallpaperStyles.error !== "")
                text: root.themeError || wallpaperStyles.error
                wrapMode: Text.WordWrap
            }

            // Bar & effects
            Panel.Section {
                title: "Bar & effects"

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    text: "󰍹 Status bar"
                    detail: root.waybarEnabled ? "Shown" : "Hidden"
                    selected: root.waybarEnabled
                    onClicked: Quickshell.execDetached([root.homeDir + "/.config/quickshell/bar/bar_toggle"])
                }

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    text: "󰂵 Glass blur"
                    detail: root.glassEnabled ? "On" : "Off"
                    selected: root.glassEnabled
                    onClicked: Quickshell.execDetached(["theme_switcher", "--toggle-glass"])
                }

                Panel.Caption {
                    text: "Bar background"
                    color: Panel.Colors.muted
                    Layout.topMargin: 2
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 3

                    Repeater {
                        model: [
                            {
                                mode: "opaque",
                                label: "󰝤 Opaque"
                            },
                            {
                                mode: "glass",
                                label: "󰂵 Glass"
                            },
                            {
                                mode: "transparent",
                                label: "󰗌 Clear"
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
                                label: "󰚌 Auto"
                            },
                            {
                                mode: "both",
                                label: "󰕰 Both"
                            },
                            {
                                mode: "github",
                                label: " GH"
                            },
                            {
                                mode: "workspace",
                                label: "󱂬 WS"
                            },
                            {
                                mode: "none",
                                label: "󰅖 Off"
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

            // Desktop & cursor
            Panel.Section {
                title: "Desktop & cursor"

                Panel.Control {
                    Layout.fillWidth: true
                    row: true
                    text: root.wallpaperPaused ? "󰐊 Live wallpaper" : "󰏤 Live wallpaper"
                    detail: root.isLiveWallpaper ? (root.wallpaperPaused ? "Paused" : "Playing") : "Static"
                    selected: root.wallpaperPaused
                    enabled: root.isLiveWallpaper
                    onClicked: Quickshell.execDetached([root.dotfilesDir + "/modules/scripts/toggle_wallpaper_pause"])
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 5

                    Panel.Caption {
                        Layout.fillWidth: true
                        text: "󰇀 Cursor theme"
                    }

                    ComboBox {
                        id: cursorChoice

                        readonly property var themes: [
                            {
                                label: "Capitaine",
                                theme: "capitaine-cursors"
                            },
                            {
                                label: "Hornet (animated)",
                                theme: "Hornet"
                            },
                            {
                                label: "Jeanne d’Arc Alter",
                                theme: "Jeanne-Darc-Alter"
                            },
                            {
                                label: "Kurumi Tokisaki",
                                theme: "Kurumi-Tokisaki"
                            }
                        ]
                        readonly property int activeIndex: Math.max(0, themes.findIndex(entry => entry.theme === root.cursorTheme))

                        Layout.preferredWidth: 108
                        implicitHeight: 16
                        padding: 0
                        leftPadding: 5
                        rightPadding: 14
                        enabled: !cursorSetter.running
                        hoverEnabled: true
                        opacity: enabled ? 1 : 0.55
                        Accessible.name: "Cursor theme"

                        textRole: "label"
                        valueRole: "theme"
                        model: themes
                        currentIndex: activeIndex
                        displayText: themes[activeIndex].label

                        indicator: Panel.Caption {
                            x: cursorChoice.width - width - 5
                            y: (cursorChoice.height - height) / 2
                            text: "▾"
                        }

                        contentItem: Panel.Caption {
                            text: cursorChoice.displayText
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                        }

                        background: Rectangle {
                            color: cursorChoice.down ? Panel.Colors.highlight : cursorChoice.hovered ? Panel.Colors.line : "transparent"
                            border.width: 1
                            border.color: cursorChoice.visualFocus ? Panel.Colors.accent : Panel.Colors.line
                        }

                        palette.mid: Panel.Colors.line
                        palette.window: Panel.Colors.bg
                        popup.popupType: Popup.Item
                        popup.y: height + 2

                        delegate: ItemDelegate {
                            id: cursorOption
                            required property int index
                            width: ListView.view.width
                            implicitHeight: 16
                            padding: 0
                            leftPadding: 5
                            rightPadding: 5
                            text: cursorChoice.textAt(index)
                            highlighted: cursorChoice.highlightedIndex === index
                            hoverEnabled: true

                            contentItem: Panel.Caption {
                                text: cursorOption.text
                                verticalAlignment: Text.AlignVCenter
                                font.bold: cursorChoice.activeIndex === cursorOption.index
                            }

                            background: Rectangle {
                                color: cursorOption.highlighted ? Panel.Colors.highlight : cursorOption.hovered ? Panel.Colors.line : "transparent"
                            }
                        }

                        onActivated: index => {
                            const theme = valueAt(index);
                            currentIndex = Qt.binding(() => cursorChoice.activeIndex);
                            if (theme === root.cursorTheme)
                                return;
                            root.cursorError = "";
                            cursorSetter.selectedTheme = theme;
                            cursorSetter.running = true;
                        }
                    }
                }

                Panel.Caption {
                    visible: root.cursorError !== ""
                    text: root.cursorError
                    color: Panel.Colors.muted
                }
            }
        }
    }
}
