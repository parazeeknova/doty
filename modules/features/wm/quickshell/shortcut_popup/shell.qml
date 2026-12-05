pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    readonly property var wabiDesktop: ["env", "PATH=" + homeDir + "/.local/bin:" + Quickshell.env("PATH"), "wabi-desktop"]
    readonly property string stateFilePath: homeDir + "/.cache/quickshell/shortcut_popup_state.json"
    readonly property var pages: [
        {
            id: "desktop",
            label: "Desktop",
            icon: "󰌌"
        },
        {
            id: "herdr",
            label: "Herdr",
            icon: "󰆍"
        },
        {
            id: "tmux",
            label: "tmux",
            icon: ""
        },
        {
            id: "fish",
            label: "Fish",
            icon: "󰈺"
        }
    ]
    property string page: pages.find(item => item.id === Quickshell.env("QS_SHORTCUT_PAGE"))?.id || "desktop"
    property var references: ({})
    property var referenceErrors: ({})
    readonly property var visibleBinds: page === "desktop" ? bindsData : references[page] || []
    readonly property bool loadingBinds: page === "desktop" ? getBindsProc.running : references[page] === undefined && !referenceErrors[page]
    property var bindsData: []
    property string searchQuery: ""
    property var flatBinds: []
    property int selectedIndex: 0
    property int pendingSelectedIndex: -1
    property bool stateLoaded: false
    property bool restoringSearch: false

    readonly property string fontName: "FiraCode Nerd Font"

    signal requestClose
    signal restoreSearchInput(string text)
    signal scrollToSelected

    function normalizeKeyToken(rawToken) {
        var token = (rawToken || "").trim();
        if (token.indexOf("desktop.universal") !== -1 && token.indexOf("SUPER") !== -1)
            return "SUPER";
        if (token.length > 1)
            token = token.replace(/^["']+/, "").replace(/["']+$/, "").trim();
        return token;
    }

    function describeKeyToken(rawToken) {
        var token = normalizeKeyToken(rawToken);
        var upper = token.toUpperCase();

        switch (upper) {
        case "SUPER":
        case "CMD":
        case "COMMAND":
        case "SUPER_L":
        case "SUPER_R":
            return {
                "raw": token,
                "icon": "󰖳",
                "label": "super",
                "role": "super"
            };
        case "CTRL":
        case "CONTROL":
        case "CONTROL_L":
        case "CONTROL_R":
            return {
                "raw": token,
                "icon": "󰘴",
                "label": "ctrl",
                "role": "ctrl"
            };
        case "SHIFT":
        case "SHIFT_L":
        case "SHIFT_R":
            return {
                "raw": token,
                "icon": "󰘶",
                "label": "shift",
                "role": "shift"
            };
        case "ALT":
        case "ALT_L":
        case "ALT_R":
            return {
                "raw": token,
                "icon": "󰘵",
                "label": "alt",
                "role": "alt"
            };
        case "RETURN":
        case "ENTER":
            return {
                "raw": token,
                "icon": "󰌑",
                "label": "ret",
                "role": "special"
            };
        case "SPACE":
            return {
                "raw": token,
                "icon": "󱁐",
                "label": "spc",
                "role": "special"
            };
        case "TAB":
            return {
                "raw": token,
                "icon": "󰌒",
                "label": "tab",
                "role": "special"
            };
        case "ESCAPE":
        case "ESC":
            return {
                "raw": token,
                "icon": "󱊷",
                "label": "esc",
                "role": "special"
            };
        case "CAPS_LOCK":
            return {
                "raw": token,
                "icon": "󰪛",
                "label": "caps",
                "role": "special"
            };
        case "PRINT":
            return {
                "raw": token,
                "icon": "󰹑",
                "label": "prt",
                "role": "special"
            };
        case "UP":
            return {
                "raw": token,
                "icon": "",
                "label": "",
                "role": "special"
            };
        case "DOWN":
            return {
                "raw": token,
                "icon": "",
                "label": "",
                "role": "special"
            };
        case "LEFT":
            return {
                "raw": token,
                "icon": "",
                "label": "",
                "role": "special"
            };
        case "RIGHT":
            return {
                "raw": token,
                "icon": "",
                "label": "",
                "role": "special"
            };
        case "SLASH":
            return {
                "raw": "/",
                "icon": "",
                "label": "/",
                "role": "char"
            };
        case "BACKSLASH":
            return {
                "raw": "\\",
                "icon": "",
                "label": "\\",
                "role": "char"
            };
        case "SEMICOLON":
            return {
                "raw": ";",
                "icon": "",
                "label": ";",
                "role": "char"
            };
        case "COMMA":
            return {
                "raw": ",",
                "icon": "",
                "label": ",",
                "role": "char"
            };
        case "BRACKETLEFT":
            return {
                "raw": "[",
                "icon": "",
                "label": "[",
                "role": "char"
            };
        case "BRACKETRIGHT":
            return {
                "raw": "]",
                "icon": "",
                "label": "]",
                "role": "char"
            };
        case "XF86AUDIORAISEVOLUME":
            return {
                "raw": token,
                "icon": "󰕾",
                "label": "vol+",
                "role": "hw"
            };
        case "XF86AUDIOLOWERVOLUME":
            return {
                "raw": token,
                "icon": "󰖀",
                "label": "vol-",
                "role": "hw"
            };
        case "XF86AUDIOMUTE":
            return {
                "raw": token,
                "icon": "󰖁",
                "label": "mute",
                "role": "hw"
            };
        case "XF86AUDIOMICMUTE":
            return {
                "raw": token,
                "icon": "󰍭",
                "label": "mic",
                "role": "hw"
            };
        case "XF86AUDIOPLAY":
        case "XF86AUDIOPAUSE":
            return {
                "raw": token,
                "icon": "󰐎",
                "label": "play",
                "role": "hw"
            };
        case "XF86AUDIONEXT":
            return {
                "raw": token,
                "icon": "󰒭",
                "label": "next",
                "role": "hw"
            };
        case "XF86AUDIOPREV":
            return {
                "raw": token,
                "icon": "󰒮",
                "label": "prev",
                "role": "hw"
            };
        case "XF86MONBRIGHTNESSUP":
            return {
                "raw": token,
                "icon": "󰃠",
                "label": "bri+",
                "role": "hw"
            };
        case "XF86MONBRIGHTNESSDOWN":
            return {
                "raw": token,
                "icon": "󰃞",
                "label": "bri-",
                "role": "hw"
            };
        case "XF86KBDBRIGHTNESSUP":
            return {
                "raw": token,
                "icon": "󰌌",
                "label": "kbd+",
                "role": "hw"
            };
        case "XF86KBDBRIGHTNESSDOWN":
            return {
                "raw": token,
                "icon": "󰌌",
                "label": "kbd-",
                "role": "hw"
            };
        case "XF86LAUNCH3":
            return {
                "raw": token,
                "icon": "󰓅",
                "label": "rog",
                "role": "hw"
            };
        case "XF86POWEROFF":
            return {
                "raw": token,
                "icon": "󰐥",
                "label": "pwr",
                "role": "power"
            };
        case "MOUSE:272":
            return {
                "raw": token,
                "icon": "󰍽",
                "label": "lmb",
                "role": "mouse"
            };
        case "MOUSE:273":
            return {
                "raw": token,
                "icon": "󰍽",
                "label": "rmb",
                "role": "mouse"
            };
        case "MOUSE_UP":
            return {
                "raw": token,
                "icon": "󰍽",
                "label": "whl↑",
                "role": "mouse"
            };
        case "MOUSE_DOWN":
            return {
                "raw": token,
                "icon": "󰍽",
                "label": "whl↓",
                "role": "mouse"
            };
        case "SWITCH:STATE:LID SWITCH":
            return {
                "raw": token,
                "icon": "󰌢",
                "label": "lid",
                "role": "hw"
            };
        default:
            return {
                "raw": token,
                "icon": "",
                "label": token.length === 1 ? token.toUpperCase() : token.toLowerCase(),
                "role": "char"
            };
        }
    }

    function parseKeyCombo(keysStr) {
        if (!keysStr)
            return [];
        var parts = keysStr.split("+");
        var out = [];
        for (var i = 0; i < parts.length; i++) {
            var cleaned = normalizeKeyToken(parts[i]);
            if (cleaned !== "")
                out.push(describeKeyToken(cleaned));
        }
        return out;
    }

    function parseReferenceKeys(keys, source) {
        const tmuxModifiers = {
            C: "ctrl",
            M: "alt",
            S: "shift"
        };
        const tmuxKeyNames = {
            BSpace: "backspace",
            BTab: "shift+tab",
            DC: "delete",
            NPage: "page down",
            PPage: "page up"
        };
        const caps = [];
        const parts = keys.split(/ (\/|›) /);
        for (let index = 0; index < parts.length; index++) {
            if (index % 2) {
                caps.push({
                    label: parts[index],
                    icon: "",
                    role: "",
                    separator: true
                });
                continue;
            }
            let chord = normalizeKeyToken(parts[index]);
            const modifiers = [];
            if (source === "tmux") {
                while (/^[CMS]-/.test(chord)) {
                    modifiers.push(describeKeyToken(tmuxModifiers[chord[0]]));
                    chord = chord.substring(2);
                }
                chord = tmuxKeyNames[chord] || chord;
            }
            const tokens = modifiers.concat(chord === "+" ? [describeKeyToken(chord)] : parseKeyCombo(chord));
            const key = tokens[tokens.length - 1];
            if (key && /^[A-Z]$/.test(key.raw) && !tokens.some(token => token.role === "shift"))
                tokens.splice(tokens.length - 1, 0, describeKeyToken("shift"));
            for (const token of tokens)
                caps.push(token);
        }
        return caps;
    }

    function keyRoleColor(role) {
        const sat = theme.accent.hslSaturation > 0 ? Math.max(0.45, Math.min(0.75, theme.accent.hslSaturation)) : 0.55;
        const light = Math.max(0.62, Math.min(0.76, theme.accent.hslLightness || 0.68));
        switch (role) {
        case "super":
            return theme.accent;
        case "ctrl":
            return Qt.hsla(0.56, sat, light, 1);
        case "shift":
            return Qt.hsla(0.77, sat, light, 1);
        case "alt":
            return Qt.hsla(0.10, sat, light, 1);
        case "special":
            return theme.tertiary;
        case "hw":
            return Qt.hsla(0.07, sat, light, 1);
        case "mouse":
            return Qt.hsla(0.47, sat, light, 1);
        case "power":
            return theme.error;
        default:
            return theme.accent;
        }
    }

    function openPage(target) {
        if (!pages.some(item => item.id === target))
            return;
        if (referenceErrors[target]) {
            const updated = Object.assign({}, referenceErrors);
            delete updated[target];
            referenceErrors = updated;
        }
        if (page === target) {
            loadReference();
            return;
        }
        if (page === "desktop")
            saveState(true);
        restoringSearch = true;
        pendingSelectedIndex = -1;
        page = target;
        searchQuery = "";
        restoreSearchInput("");
        selectedIndex = 0;
        restoringSearch = false;
        if (page === "desktop")
            stateFile.reload();
        scrollToSelected();
    }

    function loadReference() {
        if (page === "desktop" || references[page] !== undefined || referenceErrors[page] || referenceProc.running)
            return;
        referenceProc.source = page;
        referenceProc.running = true;
    }

    function updateFlatBinds() {
        var query = searchQuery.trim().toLowerCase();
        var temp = [];
        for (var i = 0; i < visibleBinds.length; i++) {
            var cat = visibleBinds[i];
            for (var j = 0; j < cat.binds.length; j++) {
                var bind = cat.binds[j];
                const text = [bind.keys, bind.description, bind.command, cat.category].join(" ").toLowerCase();
                if (!query || text.includes(query)) {
                    temp.push({
                        "keys": bind.keys,
                        "description": bind.description,
                        "cmd": bind.cmd,
                        "category": cat.category,
                        "reference": page !== "desktop",
                        "multiline": page === "tmux",
                        "parsedKeys": page === "desktop" ? parseKeyCombo(bind.keys) : parseReferenceKeys(bind.keys, page)
                    });
                }
            }
        }
        flatBinds = temp;
        if (pendingSelectedIndex >= 0 && temp.length > 0) {
            selectedIndex = Math.max(0, Math.min(pendingSelectedIndex, temp.length - 1));
            pendingSelectedIndex = -1;
            scrollToSelected();
        } else if (visibleBinds.length > 0 || pendingSelectedIndex < 0) {
            pendingSelectedIndex = -1;
            selectedIndex = 0;
        }
    }

    function saveState(detached) {
        if (!stateLoaded || page !== "desktop" || restoringSearch)
            return;
        var stateStr = JSON.stringify({
            "query": root.searchQuery,
            "selectedIndex": root.selectedIndex
        });
        var cmd = ["sh", "-c", "mkdir -p \"$1\" && printf '%s\\n' \"$2\" > \"$3\"", "save-state", root.homeDir + "/.cache/quickshell", stateStr, root.stateFilePath];
        if (detached) {
            Quickshell.execDetached(cmd);
        } else {
            saveStateProc.command = cmd;
            saveStateProc.running = false;
            saveStateProc.running = true;
        }
    }

    function executeBind(item, mouseButton, modifiers, closeCallback) {
        if (!item)
            return;
        if (item.reference) {
            copyProc.copyText = item.keys;
            copyProc.notificationTitle = "Keys Copied";
            copyProc.running = true;
            return;
        }
        saveState(true);
        if (mouseButton === Qt.RightButton) {
            if (modifiers & Qt.ShiftModifier) {
                copyProc.copyText = item.keys;
                copyProc.notificationTitle = "Keys Copied";
                copyProc.running = true;
            } else if (item.cmd) {
                copyProc.copyText = item.cmd;
                copyProc.notificationTitle = "Command Copied";
                copyProc.running = true;
            }
            closeCallback();
        } else {
            if (item.cmd)
                Quickshell.execDetached(["sh", "-c", item.cmd]);
            closeCallback();
        }
    }

    Component.onCompleted: {
        if (page === "desktop")
            stateFile.reload();
        else
            loadReference();
    }
    onPageChanged: loadReference()
    onVisibleBindsChanged: updateFlatBinds()
    onSearchQueryChanged: {
        updateFlatBinds();
        saveState(false);
    }
    onSelectedIndexChanged: saveState(false)

    Theme {
        id: theme
    }

    Process {
        id: saveStateProc

        running: false
    }

    FileView {
        id: stateFile

        path: "file://" + root.stateFilePath
        watchChanges: false
        onLoadFailed: {
            root.pendingSelectedIndex = -1;
            root.stateLoaded = true;
        }
        onLoaded: {
            if (root.page !== "desktop")
                return;
            try {
                var raw = stateFile.text().trim();
                if (raw !== "") {
                    var parsed = JSON.parse(raw);
                    var restoredQuery = (typeof parsed.query === "string") ? parsed.query : "";
                    root.pendingSelectedIndex = (typeof parsed.selectedIndex === "number" && parsed.selectedIndex >= 0) ? Math.floor(parsed.selectedIndex) : 0;
                    root.restoringSearch = true;
                    root.searchQuery = restoredQuery;
                    root.restoreSearchInput(restoredQuery);
                    root.restoringSearch = false;
                } else {
                    root.pendingSelectedIndex = -1;
                }
            } catch (e) {
                console.log("Failed to parse shortcut_popup state: " + e);
                root.pendingSelectedIndex = -1;
            }
            root.stateLoaded = true;
        }
    }

    Process {
        id: getBindsProc

        command: [root.homeDir + "/.config/quickshell/shortcut_popup/parse_binds"]
        running: true

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.bindsData = JSON.parse(this.text);
                } catch (e) {
                    console.log("Failed to parse keybinds JSON: " + e);
                }
            }
        }
    }

    Process {
        id: referenceProc

        property string source: ""
        command: root.wabiDesktop.concat(["menu", "keys", source, "--json"])

        stdout: StdioCollector {
            id: referenceOutput
        }

        stderr: StdioCollector {
            id: referenceStderr
        }

        onExited: (code, _) => {
            try {
                if (code !== 0)
                    throw new Error(referenceStderr.text.trim() || "keybinding reader exited with code " + code);
                const groups = new Map();
                for (const entry of JSON.parse(referenceOutput.text)) {
                    if (!groups.has(entry.category))
                        groups.set(entry.category, []);
                    groups.get(entry.category).push(entry);
                }
                const categories = [];
                for (const [category, binds] of groups)
                    categories.push({
                        category,
                        binds
                    });
                const updated = Object.assign({}, root.references);
                updated[source] = categories;
                root.references = updated;
                console.log("Shortcuts: loaded", source, "references");
            } catch (error) {
                console.warn("Shortcuts:", source, error);
                const updated = Object.assign({}, root.referenceErrors);
                updated[source] = true;
                root.referenceErrors = updated;
            }
            Qt.callLater(root.loadReference);
        }
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        function openPage(page: string): void {
            root.openPage(page);
        }

        target: "shortcut_popup"
    }

    Process {
        id: copyProc

        property string copyText: ""
        property string notificationTitle: ""

        command: ["sh", "-c", "echo -n \"$1\" | wl-copy && notify-send -t 1000 -h string:x-canonical-private-synchronous:shortcut-notify -a \"Shortcuts\" -i \"edit-copy\" \"$2\" \"$1\"", "sh", copyText, notificationTitle]
        running: false
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: Math.min(240, modelData.width - (theme.floatingMode ? 24 : 46))
                readonly property int cardHeight: Math.min(480, modelData.height - (theme.floatingMode ? 48 : 64))
                property real animSlideX: -cardWidth
                property real animSlideY: -cardHeight
                property real animProgress: 0
                property real animOpacity: 0

                function closePopup() {
                    if (isClosing)
                        return;

                    isClosing = true;
                    root.saveState(true);
                    introAnim.stop();
                    exitAnim.start();
                }

                screen: modelData
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: true
                color: "transparent"
                implicitWidth: cardWidth + 1
                implicitHeight: theme.floatingMode ? (cardHeight + 1) : (cardHeight + 2 * endStub)

                Component.onCompleted: {
                    win.animSlideX = -win.cardWidth;
                    win.animSlideY = -Math.max(120, win.cardHeight);
                    introAnim.start();
                    searchInput.forceActiveFocus();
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
                    onCleared: win.closePopup()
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
                    y: theme.floatingMode ? 1 : win.endStub
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Rectangle {
                        id: mainContainer

                        x: theme.floatingMode ? 0 : (win.animSlideX - (barAttachment.expanded ? 1 : 0))
                        y: theme.floatingMode ? (win.animSlideY - (barAttachment.expanded ? 1 : 0)) : 0
                        width: parent.width + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        height: parent.height + (theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        opacity: win.animOpacity
                        color: theme.popupBgColor
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        focus: true

                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                win.closePopup();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                                const index = root.pages.findIndex(item => item.id === root.page);
                                const offset = event.key === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier) ? -1 : 1;
                                root.openPage(root.pages[(index + offset + root.pages.length) % root.pages.length].id);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up || (event.key === Qt.Key_P && (event.modifiers & Qt.ControlModifier))) {
                                if (root.selectedIndex > 0) {
                                    root.selectedIndex--;
                                    bindsList.positionViewAtIndex(root.selectedIndex, ListView.Contain);
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down || (event.key === Qt.Key_N && (event.modifiers & Qt.ControlModifier))) {
                                if (root.selectedIndex < root.flatBinds.length - 1) {
                                    root.selectedIndex++;
                                    bindsList.positionViewAtIndex(root.selectedIndex, ListView.Contain);
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_U && (event.modifiers & Qt.ControlModifier)) {
                                searchInput.text = "";
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                if (root.flatBinds.length > 0 && root.selectedIndex >= 0 && root.selectedIndex < root.flatBinds.length)
                                    root.executeBind(root.flatBinds[root.selectedIndex], Qt.LeftButton, Qt.NoModifier, win.closePopup);
                                event.accepted = true;
                            }
                        }

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 6
                            anchors.leftMargin: theme.floatingMode ? 6 : 7
                            anchors.topMargin: theme.floatingMode ? 7 : 6
                            spacing: 5

                            // Header
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6

                                Text {
                                    text: "󰌌"
                                    color: theme.accent
                                    font.family: root.fontName
                                    font.pixelSize: 12
                                    renderType: Text.NativeRendering
                                }

                                Text {
                                    text: "shortcuts"
                                    color: theme.accent
                                    font.family: root.fontName
                                    font.pixelSize: 10
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                    Layout.fillWidth: true
                                }

                                Text {
                                    id: countText

                                    text: root.flatBinds.length + " binds"
                                    color: Qt.alpha(theme.accent, 0.72)
                                    font.family: root.fontName
                                    font.pixelSize: 8
                                    renderType: Text.NativeRendering
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 4

                                Repeater {
                                    model: root.pages

                                    delegate: Rectangle {
                                        id: tab

                                        required property var modelData
                                        readonly property bool selected: modelData.id === root.page

                                        Layout.fillWidth: true
                                        Layout.preferredWidth: 1
                                        Layout.preferredHeight: 19
                                        color: selected || tabMouse.containsMouse ? Qt.alpha(theme.accent, 0.14) : "transparent"
                                        border.color: selected ? theme.accent : Qt.alpha(theme.accent, 0.2)
                                        border.width: 1

                                        Text {
                                            anchors.centerIn: parent
                                            text: tab.modelData.icon + " " + tab.modelData.label
                                            color: tab.selected ? theme.accent : theme.fg_light
                                            font.family: root.fontName
                                            font.pixelSize: 9
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            id: tabMouse

                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                root.openPage(tab.modelData.id);
                                                searchInput.forceActiveFocus();
                                            }
                                        }
                                    }
                                }
                            }

                            // Search Bar (icon + placeholder + clear + animated underline)
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 20
                                color: "transparent"

                                Text {
                                    id: searchIcon

                                    anchors.left: parent.left
                                    anchors.leftMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.verticalCenterOffset: -1
                                    width: 14
                                    horizontalAlignment: Text.AlignHCenter
                                    text: ""
                                    color: (searchInput.activeFocus && searchInput.text !== "") ? theme.accent : Qt.alpha(theme.accent, 0.65)
                                    font.family: root.fontName
                                    font.pointSize: 7.5
                                    renderType: Text.NativeRendering

                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 150
                                            easing.type: Easing.OutQuad
                                        }
                                    }
                                }

                                TextInput {
                                    id: searchInput

                                    anchors.left: searchIcon.right
                                    anchors.leftMargin: 6
                                    anchors.right: clearBtn.visible ? clearBtn.left : parent.right
                                    anchors.rightMargin: clearBtn.visible ? 4 : 0
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    anchors.bottomMargin: 2
                                    verticalAlignment: TextInput.AlignVCenter
                                    color: theme.accent
                                    selectionColor: Qt.alpha(theme.accent, 0.3)
                                    selectedTextColor: theme.accent
                                    font.family: root.fontName
                                    font.pointSize: 8
                                    focus: true
                                    clip: true
                                    Component.onCompleted: {
                                        if (root.searchQuery !== "") {
                                            root.restoringSearch = true;
                                            searchInput.text = root.searchQuery;
                                            searchInput.cursorPosition = searchInput.text.length;
                                            root.restoringSearch = false;
                                        }
                                    }
                                    onTextChanged: {
                                        if (!root.restoringSearch) {
                                            root.pendingSelectedIndex = -1;
                                            root.searchQuery = text;
                                        }
                                    }

                                    Connections {
                                        function onRestoreSearchInput(text) {
                                            root.restoringSearch = true;
                                            searchInput.text = text;
                                            searchInput.cursorPosition = searchInput.text.length;
                                            root.restoringSearch = false;
                                        }

                                        target: root
                                    }

                                    Text {
                                        text: "search keybinds, keys, category..."
                                        color: Qt.alpha(theme.accent, 0.55)
                                        font.family: root.fontName
                                        font.pointSize: 8
                                        visible: searchInput.text === ""
                                        anchors.fill: parent
                                        verticalAlignment: Text.AlignVCenter
                                        elide: Text.ElideRight
                                        renderType: Text.NativeRendering
                                    }
                                }

                                Rectangle {
                                    id: clearBtn

                                    visible: searchInput.text !== ""
                                    anchors.right: parent.right
                                    anchors.rightMargin: 2
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.verticalCenterOffset: -1
                                    width: 14
                                    height: 14
                                    color: clearMouse.containsMouse ? Qt.alpha(theme.accent, 0.15) : "transparent"

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰅖"
                                        color: clearMouse.containsMouse ? theme.accent : Qt.alpha(theme.accent, 0.65)
                                        font.family: root.fontName
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        id: clearMouse

                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            searchInput.text = "";
                                            searchInput.forceActiveFocus();
                                        }
                                    }
                                }

                                Rectangle {
                                    anchors.bottom: parent.bottom
                                    width: parent.width
                                    height: 1
                                    color: searchInput.activeFocus ? theme.accent : Qt.alpha(theme.accent, 0.4)

                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 150
                                            easing.type: Easing.OutQuad
                                        }
                                    }
                                }
                            }

                            // Binds List + Empty State
                            Item {
                                Layout.fillWidth: true
                                Layout.fillHeight: true

                                ListView {
                                    id: bindsList

                                    anchors.fill: parent
                                    model: root.flatBinds
                                    clip: true
                                    spacing: 2
                                    visible: root.flatBinds.length > 0

                                    Connections {
                                        function onScrollToSelected() {
                                            Qt.callLater(() => {
                                                if (root.selectedIndex >= 0 && root.selectedIndex < root.flatBinds.length)
                                                    bindsList.positionViewAtIndex(root.selectedIndex, ListView.Contain);
                                            });
                                        }

                                        target: root
                                    }

                                    delegate: ColumnLayout {
                                        id: bindEntry

                                        required property var modelData
                                        required property int index
                                        readonly property bool showCategory: {
                                            if (bindEntry.index === 0)
                                                return true;
                                            if (bindEntry.index > 0 && root.flatBinds && bindEntry.index < root.flatBinds.length)
                                                return root.flatBinds[bindEntry.index].category !== root.flatBinds[bindEntry.index - 1].category;
                                            return false;
                                        }

                                        width: bindsList.width
                                        spacing: 2

                                        // Category Header
                                        Item {
                                            Layout.fillWidth: true
                                            Layout.topMargin: bindEntry.index === 0 ? 0 : 4
                                            visible: bindEntry.showCategory
                                            implicitHeight: visible ? 16 : 0

                                            RowLayout {
                                                anchors.fill: parent
                                                spacing: 6

                                                Rectangle {
                                                    width: 2
                                                    height: 9
                                                    color: theme.accent
                                                }

                                                Text {
                                                    text: bindEntry.modelData.category.toLowerCase()
                                                    renderType: Text.NativeRendering
                                                    color: theme.accent
                                                    font.family: root.fontName
                                                    font.pixelSize: 9
                                                    font.bold: true
                                                }

                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    height: 1
                                                    color: Qt.alpha(theme.accent, 0.18)
                                                }
                                            }
                                        }

                                        // Bind Row
                                        Rectangle {
                                            id: bindCard

                                            readonly property bool isSelected: root.selectedIndex === bindEntry.index

                                            Layout.fillWidth: true
                                            implicitHeight: Math.max(22, bindContent.implicitHeight + 4)
                                            radius: 0
                                            color: isSelected ? Qt.alpha(theme.accent, 0.12) : "transparent"
                                            border.width: 0

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 100
                                                }
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                                cursorShape: Qt.PointingHandCursor
                                                onEntered: root.selectedIndex = bindEntry.index
                                                onClicked: mouse => root.executeBind(bindEntry.modelData, mouse.button, mouse.modifiers, win.closePopup)
                                            }

                                            GridLayout {
                                                id: bindContent

                                                anchors.left: parent.left
                                                anchors.leftMargin: 4
                                                anchors.right: parent.right
                                                anchors.rightMargin: 4
                                                anchors.verticalCenter: parent.verticalCenter
                                                columns: bindEntry.modelData.reference ? 1 : 2
                                                columnSpacing: 5
                                                rowSpacing: 2

                                                Text {
                                                    text: bindEntry.modelData.description
                                                    renderType: Text.NativeRendering
                                                    color: bindCard.isSelected ? theme.accent : Qt.alpha(theme.accent, 0.72)
                                                    font.family: root.fontName
                                                    font.pixelSize: 9
                                                    Layout.fillWidth: true
                                                    Layout.row: bindEntry.modelData.reference ? 1 : 0
                                                    Layout.column: 0
                                                    wrapMode: bindEntry.modelData.multiline ? Text.Wrap : Text.NoWrap
                                                    elide: bindEntry.modelData.multiline ? Text.ElideNone : Text.ElideRight

                                                    Behavior on color {
                                                        ColorAnimation {
                                                            duration: 100
                                                        }
                                                    }
                                                }

                                                Flow {
                                                    spacing: 2
                                                    Layout.row: 0
                                                    Layout.column: bindEntry.modelData.reference ? 0 : 1
                                                    Layout.fillWidth: bindEntry.modelData.reference
                                                    Layout.alignment: Qt.AlignVCenter

                                                    Repeater {
                                                        model: bindEntry.modelData.parsedKeys

                                                        delegate: Item {
                                                            id: keySlot

                                                            required property var modelData
                                                            required property int index

                                                            width: modelData.separator ? keySeparator.implicitWidth + 4 : keyCap.width
                                                            height: 18

                                                            Text {
                                                                id: keySeparator

                                                                anchors.centerIn: parent
                                                                visible: !!keySlot.modelData.separator
                                                                text: visible ? keySlot.modelData.label : ""
                                                                color: Qt.alpha(theme.accent, 0.65)
                                                                font.family: root.fontName
                                                                font.pixelSize: 9
                                                            }

                                                            Rectangle {
                                                                id: keyCap

                                                                visible: !keySlot.modelData.separator

                                                                readonly property bool isHovered: keyMouse.containsMouse
                                                                readonly property bool isPressed: keyMouse.pressed
                                                                readonly property color capColor: root.keyRoleColor(keySlot.modelData.role)

                                                                width: Math.max(16, capContent.implicitWidth + 7)
                                                                height: isPressed ? 15 : 16
                                                                y: isPressed ? 2 : (isHovered ? 0 : 1)
                                                                radius: 0
                                                                color: isPressed ? Qt.alpha(capColor, 0.34) : (isHovered ? Qt.alpha(capColor, 0.24) : (bindCard.isSelected ? Qt.alpha(capColor, 0.14) : Qt.alpha(theme.bg_dark, 0.85)))
                                                                border.width: 1
                                                                border.color: (isHovered || isPressed) ? capColor : (bindCard.isSelected ? Qt.alpha(capColor, 0.65) : Qt.alpha(capColor, 0.35))

                                                                Behavior on y {
                                                                    NumberAnimation {
                                                                        duration: 80
                                                                        easing.type: Easing.OutCubic
                                                                    }
                                                                }

                                                                Behavior on height {
                                                                    NumberAnimation {
                                                                        duration: 80
                                                                        easing.type: Easing.OutCubic
                                                                    }
                                                                }

                                                                Behavior on color {
                                                                    ColorAnimation {
                                                                        duration: 100
                                                                    }
                                                                }

                                                                Behavior on border.color {
                                                                    ColorAnimation {
                                                                        duration: 100
                                                                    }
                                                                }

                                                                // Tactile keycap bottom bevel lip
                                                                Rectangle {
                                                                    anchors.left: parent.left
                                                                    anchors.right: parent.right
                                                                    anchors.bottom: parent.bottom
                                                                    height: keyCap.isPressed ? 1 : 2
                                                                    color: (keyCap.isHovered || keyCap.isPressed) ? keyCap.capColor : Qt.alpha(keyCap.capColor, 0.45)

                                                                    Behavior on color {
                                                                        ColorAnimation {
                                                                            duration: 100
                                                                        }
                                                                    }
                                                                }

                                                                Row {
                                                                    id: capContent

                                                                    anchors.centerIn: parent
                                                                    anchors.verticalCenterOffset: -0.5
                                                                    spacing: 2

                                                                    Text {
                                                                        visible: keySlot.modelData.icon !== ""
                                                                        anchors.verticalCenter: parent.verticalCenter
                                                                        text: keySlot.modelData.icon
                                                                        color: (keyCap.isHovered || keyCap.isPressed || bindCard.isSelected) ? keyCap.capColor : Qt.alpha(keyCap.capColor, 0.9)
                                                                        font.family: root.fontName
                                                                        font.pixelSize: 8
                                                                        renderType: Text.NativeRendering
                                                                    }

                                                                    Text {
                                                                        visible: keySlot.modelData.label !== ""
                                                                        anchors.verticalCenter: parent.verticalCenter
                                                                        text: keySlot.modelData.label
                                                                        color: (keyCap.isHovered || keyCap.isPressed || bindCard.isSelected) ? keyCap.capColor : Qt.alpha(keyCap.capColor, 0.9)
                                                                        font.family: root.fontName
                                                                        font.pixelSize: 7
                                                                        font.bold: true
                                                                        renderType: Text.NativeRendering
                                                                    }
                                                                }

                                                                MouseArea {
                                                                    id: keyMouse

                                                                    anchors.fill: parent
                                                                    hoverEnabled: true
                                                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                                                    cursorShape: Qt.PointingHandCursor
                                                                    onEntered: root.selectedIndex = bindEntry.index
                                                                    onClicked: mouse => root.executeBind(bindEntry.modelData, mouse.button, mouse.modifiers, win.closePopup)
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                // Empty state
                                Column {
                                    anchors.centerIn: parent
                                    spacing: 6
                                    visible: root.flatBinds.length === 0

                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: "󰌌"
                                        color: Qt.alpha(theme.accent, 0.65)
                                        font.family: root.fontName
                                        font.pixelSize: 18
                                        renderType: Text.NativeRendering
                                    }

                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: root.loadingBinds ? "loading shortcuts..." : (root.referenceErrors[root.page] ? "could not read " + root.page + " shortcuts" : "no matching shortcuts")
                                        color: Qt.alpha(theme.accent, 0.65)
                                        font.family: root.fontName
                                        font.pixelSize: 9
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
}
