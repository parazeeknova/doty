import QtMultimedia
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "wallpaper_style" as WallpaperStyle

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    readonly property string wallpaperHelper: root.homeDir + "/.config/quickshell/wallpaper_switcher/set_wallpaper"
    property var launchScreen: null
    readonly property var pickerList: panels.instances[0]?.wallpaperList ?? null
    property var wallpapers: []
    property var filteredWallpapers: []
    property var searchIndex: ({})
    property string searchQuery: ""
    property string activeWallpaper: ""
    property string lastWallpaperPath: ""
    property int selectedIndex: -2
    property bool isReady: false
    property bool lastWallpaperLoaded: false
    property bool allowVideoPreview: false
    property bool isClearingSearch: false
    property int preSearchIndex: 0
    property string preSearchPath: ""
    property bool barClosedNotified: false
    property bool barShrinkReady: false
    property bool themesVisible: false
    property bool childTrackVisible: false
    readonly property bool canReveal: root.isReady && root.barShrinkReady
    property int activeTrack: 0
    property string applyError: ""
    property var queuedApply: null
    readonly property bool closingAfterApply: (queuedApply?.close ?? false) || (commitProc.running && commitProc.closeAfterApply)
    readonly property int trackCount: styleModel.styled ? 3 : 2
    readonly property int visibleTrackCount: root.themesVisible ? (root.childTrackVisible && styleModel.styled ? 3 : 2) : 1
    readonly property var selectedWallpaper: root.filteredWallpapers[root.pickerList?.wallpaperIndex ?? -1]

    signal requestClose(bool force)

    function notifyBarState(isOpen) {
        if (!isOpen && root.barClosedNotified)
            return;
        if (!isOpen)
            root.barClosedNotified = true;
        Quickshell.execDetached(["quickshell", "-c", "bar", "ipc", "call", "bar", isOpen ? "wallpaperOpen" : "wallpaperClose"]);
    }

    function setLastWallpaper(path) {
        root.lastWallpaperLoaded = true;
        root.lastWallpaperPath = path;
        root.selectLastWallpaper();
    }

    function selectLastWallpaper() {
        if (!root.lastWallpaperLoaded || root.wallpapers.length === 0)
            return;

        var indexToSelect = 0;
        if (root.lastWallpaperPath !== "") {
            for (var i = 0; i < root.wallpapers.length; i++) {
                if (root.wallpapers[i].path === root.lastWallpaperPath) {
                    indexToSelect = i;
                    break;
                }
            }
        }
        root.selectedIndex = indexToSelect;
        root.isReady = true;
    }

    function fuzzyScore(query, text) {
        var q = query.toLowerCase();
        var t = text.toLowerCase();
        if (t === q)
            return 1000;
        if (t.indexOf(q) === 0)
            return 800 + Math.max(0, 100 - t.length);
        if (t.indexOf(q) !== -1)
            return 600 + Math.max(0, 100 - t.length);

        var qi = 0;
        var score = 0;
        var lastMatch = -2;
        for (var ti = 0; ti < t.length && qi < q.length; ti++) {
            if (t[ti] === q[qi]) {
                score += 10;
                if (lastMatch === ti - 1)
                    score += 15;
                lastMatch = ti;
                qi++;
            }
        }
        if (qi === q.length) {
            score += 200;
            score += Math.floor((q.length / Math.max(1, t.length)) * 100);
            return score;
        }
        return -1;
    }

    function filterWallpapers() {
        const view = root.pickerList;
        if (view)
            view.suppressApply = true;
        if (searchQuery.trim() === "") {
            filteredWallpapers = wallpapers;
        } else {
            var q = searchQuery.trim().toLowerCase();
            var words = q.split(/\s+/);

            var scored = [];
            for (var i = 0; i < wallpapers.length; i++) {
                var wp = wallpapers[i];
                var stem = wp.path.split("/").pop().replace(/\.[^/.]+$/, "").toLowerCase();
                var totalScore = 0;
                var matched = true;

                for (var wi = 0; wi < words.length; wi++) {
                    var w = words[wi];
                    var bestScore = fuzzyScore(w, stem);

                    var entry = searchIndex[wp.path];
                    if (entry) {
                        for (var j = 0; j < entry.words.length; j++) {
                            var ws = fuzzyScore(w, entry.words[j]);
                            if (ws > bestScore)
                                bestScore = ws;
                        }
                    }

                    if (bestScore < 0) {
                        matched = false;
                        break;
                    }
                    totalScore += bestScore;
                }

                if (matched)
                    scored.push({
                        score: totalScore,
                        wp: wp
                    });
            }

            scored.sort(function (a, b) {
                return b.score - a.score;
            });
            var temp = [];
            for (var k = 0; k < scored.length; k++)
                temp.push(scored[k].wp);
            filteredWallpapers = temp;
        }

        if (view) {
            view.selectWallpaper(0);
            suppressResetTimer.restart();
        }
    }

    function scanWallpapers() {
        scanProc.running = false;
        scanProc.running = true;
    }

    function applyWallpaper(path) {
        root.activeWallpaper = path;
        applyTimer.restart();
    }

    function applySelection(path, close, styleArgs = styleModel.styleArguments()) {
        if (path === "" || !styleModel.stateReady || root.closingAfterApply)
            return;
        applyTimer.stop();
        root.applyError = "";
        root.queuedApply = {
            command: [root.wallpaperHelper, "--commit", path].concat(styleArgs),
            close: close
        };
        if (close) {
            styleApplyTimer.stop();
            runQueuedApply();
        } else {
            styleApplyTimer.restart();
        }
    }

    function confirmWallpaper(path) {
        root.applySelection(path, true);
    }

    function runQueuedApply() {
        if (commitProc.running || root.queuedApply === null)
            return;
        const request = root.queuedApply;
        root.queuedApply = null;
        commitProc.closeAfterApply = request.close;
        commitProc.command = request.command;
        commitProc.running = true;
    }

    function stepTrack(track, direction) {
        if (root.closingAfterApply)
            return;
        if (track === 0 && root.pickerList) {
            root.pickerList.stepWallpaper(direction);
        } else if (track === 1) {
            styleModel.stepFamily(direction);
        } else if (track === 2) {
            styleModel.stepVariant(direction);
        } else if (track === 3 && styleModel.styled) {
            styleModel.setStrength(styleModel.selection.strength + 5 * direction);
        }
    }

    onWallpapersChanged: {
        root.selectLastWallpaper();
    }
    Component.onCompleted: {
        const name = Hyprland.focusedMonitor?.name;
        root.launchScreen = Quickshell.screens.find(screen => screen.name === name) ?? Quickshell.screens[0] ?? null;
        root.notifyBarState(true);
        scanWallpapers();
    }
    Component.onDestruction: {
        root.notifyBarState(false);
    }

    Timer {
        id: barShrinkTimer

        interval: 120
        repeat: false
        running: true
        onTriggered: {
            root.barShrinkReady = true;
        }
    }

    Timer {
        id: themesRevealTimer

        interval: 95
        repeat: false
        running: false
        onTriggered: {
            root.themesVisible = true;
        }
    }

    Timer {
        id: videoPreviewDelayTimer

        interval: 200
        repeat: false
        running: true
        onTriggered: {
            root.allowVideoPreview = true;
        }
    }

    Theme {
        id: pickerTheme
    }

    WallpaperStyle.WallpaperStyles {
        id: styleModel
        helper: root.wallpaperHelper
        wallpaper: root.selectedWallpaper?.path ?? ""
        onDraftChanged: (path, palette, strength) => root.applySelection(path, false, ["--style", palette, String(strength)])
        onStyledChanged: {
            if (!styled && root.activeTrack === 2)
                root.activeTrack = 1;
        }
    }

    Process {
        id: commitProc
        property bool closeAfterApply: false
        stderr: StdioCollector {
            id: commitError
        }
        onExited: (code, status) => {
            if (code !== 0 || status !== 0) {
                const errors = commitError.text.trim().split("\n");
                root.applyError = errors[errors.length - 1] || "Could not apply wallpaper";
                console.warn("Wallpaper apply failed:", commitError.text.trim());
            } else if (commitProc.closeAfterApply) {
                root.requestClose(true);
                return;
            }
            if (!styleApplyTimer.running)
                root.runQueuedApply();
        }
    }

    IpcHandler {
        function close() {
            root.requestClose(false);
        }

        target: "wallpaper_switcher"
    }

    FileView {
        id: lastWallpaperWatcher

        path: "file://" + root.homeDir + "/.cache/last_wallpaper"
        watchChanges: true
        onLoaded: {
            root.setLastWallpaper(lastWallpaperWatcher.text().trim());
        }
        onFileChanged: reload()
        onLoadFailed: root.setLastWallpaper("")
    }

    FileView {
        id: searchIndexWatcher

        path: "file://" + (Quickshell.env("WALLPAPER_THUMB_CACHE") || root.homeDir + "/.cache/quickshell/wallpaper_switcher/thumbs") + "/search_index.json"
        watchChanges: true
        onLoaded: {
            try {
                const entries = JSON.parse(searchIndexWatcher.text());
                const byPath = Object.create(null);
                for (const entry of entries)
                    byPath[entry.path] = entry;
                root.searchIndex = byPath;
            } catch (e) {
                root.searchIndex = ({});
            }
        }
        onFileChanged: reload()
    }

    Process {
        id: scanProc

        command: [root.homeDir + "/.config/quickshell/wallpaper_switcher/wallpaper_thumb_watcher", "--print"]
        running: false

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
                root.filterWallpapers();
            }
        }
    }

    Timer {
        id: styleApplyTimer
        interval: 110
        onTriggered: root.runQueuedApply()
    }

    Timer {
        id: applyTimer

        interval: 260
        repeat: false
        running: false
        onTriggered: {
            if (commitProc.running || root.queuedApply !== null) {
                applyTimer.restart();
            } else if (root.activeWallpaper !== "") {
                Quickshell.execDetached([root.wallpaperHelper, "--preview", root.activeWallpaper]);
            }
        }
    }

    Timer {
        id: searchDebounce

        interval: 80
        repeat: false
        onTriggered: root.filterWallpapers()
    }

    Timer {
        id: suppressResetTimer

        interval: 0
        repeat: false
        onTriggered: {
            if (root.pickerList)
                root.pickerList.suppressApply = false;
        }
    }

    Timer {
        id: clearResetTimer

        interval: 50
        repeat: false
        onTriggered: root.isClearingSearch = false
    }

    Variants {
        id: panels

        model: root.launchScreen ? [root.launchScreen] : []

        delegate: Component {
            PanelWindow {
                id: win

                required property var modelData
                property alias wallpaperList: listView
                property bool isClosing: false
                property real animSlideX: 0
                property real animOpacity: 0
                property bool hasInitialized: false
                readonly property int centerCardShift: 38
                readonly property int carouselWidth: 338 + centerCardShift

                function closePopup(force = false) {
                    if (isClosing || (root.closingAfterApply && !force))
                        return;

                    if (!force && (root.activeWallpaper !== "" || styleModel.edited) && root.selectedWallpaper) {
                        root.confirmWallpaper(root.selectedWallpaper.path);
                        return;
                    }
                    isClosing = true;
                    barShrinkTimer.stop();
                    themesRevealTimer.stop();
                    applyTimer.stop();
                    styleApplyTimer.stop();
                    if (!hasInitialized) {
                        root.notifyBarState(false);
                        Qt.quit();
                        return;
                    }
                    if (root.childTrackVisible && (styleModel.styled || variantArc.visible)) {
                        root.childTrackVisible = false;
                        closeThemesTimer.start();
                    } else if (root.themesVisible || familyArc.visible) {
                        root.themesVisible = false;
                        closeWallpapersTimer.start();
                    } else {
                        root.notifyBarState(false);
                        exitAnim.start();
                    }
                }

                function initializeAndStart() {
                    if (hasInitialized || !root.canReveal)
                        return;

                    hasInitialized = true;
                    restoreTimer.start();
                    introAnim.start();
                    themesRevealTimer.restart();
                }

                function restoreSelection() {
                    if (root.selectedIndex < 0 || root.filteredWallpapers.length === 0)
                        return;

                    var restoredIndex = 0;
                    for (var i = 0; i < root.filteredWallpapers.length; i++) {
                        if (root.filteredWallpapers[i].path === root.wallpapers[root.selectedIndex].path) {
                            restoredIndex = i;
                            break;
                        }
                    }

                    listView.suppressApply = true;
                    listView.selectWallpaper(restoredIndex);
                    listView.suppressApply = false;
                    listView.isInitialized = true;
                }

                screen: modelData
                color: "transparent"
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: true
                WlrLayershell.namespace: "wallpaper_switcher"
                WlrLayershell.layer: WlrLayer.Top
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
                implicitWidth: carouselWidth + ((root.childTrackVisible || variantArc.visible) ? 263 : (root.themesVisible || familyArc.visible) ? 123 : 8)
                implicitHeight: Math.min(870, modelData.height - 24)
                Component.onCompleted: {
                    if (root.canReveal)
                        win.initializeAndStart();
                }

                Connections {
                    function onRequestClose(force) {
                        win.closePopup(force);
                    }

                    function onCanRevealChanged() {
                        if (root.canReveal)
                            win.initializeAndStart();
                    }

                    target: root
                }

                Timer {
                    id: closeThemesTimer

                    interval: 75
                    repeat: false
                    running: false
                    onTriggered: {
                        root.themesVisible = false;
                        closeWallpapersTimer.start();
                    }
                }

                Timer {
                    id: closeWallpapersTimer

                    interval: 75
                    repeat: false
                    running: false
                    onTriggered: {
                        root.notifyBarState(false);
                        exitAnim.start();
                    }
                }

                Timer {
                    id: restoreTimer

                    interval: 16
                    repeat: false
                    running: false
                    onTriggered: {
                        win.restoreSelection();
                        slideContent.forceActiveFocus();
                    }
                }

                anchors {
                    left: true
                    right: false
                    top: false
                    bottom: false
                }

                margins {
                    left: pickerTheme.floatingMode ? 12 : 24
                }

                ParallelAnimation {
                    id: introAnim

                    NumberAnimation {
                        target: win
                        property: "animSlideX"
                        from: -(win.carouselWidth + 8)
                        to: 0
                        duration: 120
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animOpacity"
                        from: 0
                        to: 1
                        duration: 95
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
                        to: -(win.carouselWidth + 8)
                        duration: 105
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animOpacity"
                        from: 1
                        to: 0
                        duration: 90
                        easing.type: Easing.InCubic
                    }
                }

                Item {
                    x: 0
                    y: 0
                    width: parent.width
                    height: parent.height
                    clip: true

                    Item {
                        id: slideContent

                        width: parent.width
                        height: parent.height
                        x: win.animSlideX
                        opacity: win.animOpacity
                        focus: true

                        readonly property real wallpaperCenter: mainLayout.y + listView.y + (listView.currentItem ? listView.currentItem.y - listView.contentY + listView.slotHeight / 2 : listView.height / 2)

                        ThumbnailPreviews {
                            id: thumbnails

                            helper: root.wallpaperHelper
                            thumbnail: root.selectedWallpaper?.thumb ?? ""
                            strength: styleModel.selection.strength
                            palettes: [styleModel.selection.palette].concat(familyArc.visiblePalettes, variantArc.visiblePalettes)
                        }

                        Keys.onPressed: event => {
                            if (win.isClosing || root.closingAfterApply) {
                                event.accepted = true;
                                return;
                            }
                            if (event.key === Qt.Key_Escape) {
                                if (root.searchQuery !== "") {
                                    root.isClearingSearch = true;
                                    searchDebounce.stop();
                                    root.searchQuery = "";
                                    root.filteredWallpapers = root.wallpapers;
                                    var restoreIdx = 0;
                                    if (root.preSearchPath !== "") {
                                        for (var i = 0; i < root.filteredWallpapers.length; i++) {
                                            if (root.filteredWallpapers[i].path === root.preSearchPath) {
                                                restoreIdx = i;
                                                break;
                                            }
                                        }
                                    } else {
                                        restoreIdx = root.preSearchIndex;
                                    }
                                    listView.selectWallpaper(restoreIdx);
                                    clearResetTimer.restart();
                                    event.accepted = true;
                                } else {
                                    win.closePopup();
                                    event.accepted = true;
                                }
                            } else if (event.key === Qt.Key_Up) {
                                root.stepTrack(root.activeTrack, -1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down) {
                                root.stepTrack(root.activeTrack, 1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier) && !root.childTrackVisible) {
                                themesRevealTimer.stop();
                                root.themesVisible = true;
                                root.childTrackVisible = true;
                                root.activeTrack = (root.activeTrack === 0) ? 1 : (styleModel.styled ? 2 : 1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Right || (event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier))) {
                                const count = root.visibleTrackCount;
                                if (count > 1)
                                    root.activeTrack = (root.activeTrack + 1) % count;
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backtab || event.key === Qt.Key_Tab) {
                                const count = root.visibleTrackCount;
                                if (count > 1)
                                    root.activeTrack = (root.activeTrack + count - 1) % count;
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Plus || event.key === Qt.Key_Equal || event.key === Qt.Key_Minus) {
                                if (root.childTrackVisible)
                                    root.stepTrack(3, event.key === Qt.Key_Minus ? -1 : 1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Enter || event.key === Qt.Key_Return) {
                                if (root.selectedWallpaper)
                                    root.confirmWallpaper(root.selectedWallpaper.path);
                                else
                                    win.closePopup();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Backspace) {
                                if (root.searchQuery.length > 0) {
                                    root.searchQuery = root.searchQuery.slice(0, -1);
                                    searchDebounce.restart();
                                }
                                event.accepted = true;
                            } else if (event.text !== "" && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
                                root.activeTrack = 0;
                                if (root.searchQuery === "") {
                                    root.preSearchIndex = listView.wallpaperIndex;
                                    root.preSearchPath = root.selectedWallpaper?.path ?? "";
                                }
                                root.searchQuery += event.text;
                                searchDebounce.restart();
                                event.accepted = true;
                            }
                        }
                        Component.onCompleted: forceActiveFocus()

                        Column {
                            id: mainLayout

                            z: 2
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.margins: 4
                            width: win.carouselWidth
                            height: Math.max(0, parent.height - 8)
                            spacing: 0

                            // Vertical curved coverflow stack
                            ListView {
                                id: listView

                                property bool isInitialized: false
                                property bool suppressApply: false
                                readonly property int outerCardDistance: 4
                                readonly property real depthFalloff: 0.40
                                readonly property int cardGap: 5
                                readonly property int wallpaperCount: root.filteredWallpapers.length
                                readonly property int cycleStart: wallpaperCount > 1 ? Math.ceil((outerCardDistance + 8) / wallpaperCount) * wallpaperCount : 0
                                readonly property int wallpaperIndex: currentIndex >= 0 && wallpaperCount > 0 ? currentIndex % wallpaperCount : -1
                                readonly property real outerCardExtent: {
                                    let extent = 0.5;
                                    for (let distance = 1; distance <= outerCardDistance; ++distance)
                                        extent += cardScale(distance);
                                    return extent;
                                }
                                readonly property real cardWidth: Math.max(1, Math.min(width - 54 - win.centerCardShift, Math.floor((height / 2 - outerCardDistance * cardGap - 2) * 16 / (9 * outerCardExtent))))
                                readonly property real cardHeight: Math.round(cardWidth * 9 / 16)
                                readonly property int slotHeight: Math.ceil(cardStep(0))
                                readonly property real centerInset: Math.max(0, (height - slotHeight) / 2)
                                // Cards toward the ends are drawn closer to center than their ListView slots.
                                readonly property int extraDisplayMargin: Math.max(0, Math.ceil((outerCardDistance + 0.5) * slotHeight - height / 2))

                                function cardScale(distance: real): real {
                                    return Math.max(0.3, 1 / (1 + distance * depthFalloff + Math.max(0, distance - 2) * 0.34));
                                }

                                function cardStep(distance: real): real {
                                    return cardGap + cardHeight * (cardScale(distance) + cardScale(distance + 1)) / 2;
                                }

                                function cardCenter(distance: real): real {
                                    // Interpolate between packed positions as the list scrolls.
                                    const whole = Math.floor(distance);
                                    let center = 0;
                                    for (let index = 0; index < whole; ++index)
                                        center += cardStep(index);
                                    return center + (distance - whole) * cardStep(whole);
                                }

                                function selectWallpaper(index: int) {
                                    if (index < 0 || index >= wallpaperCount)
                                        return;
                                    currentIndex = cycleStart + index;
                                    positionViewAtIndex(currentIndex, ListView.Center);
                                }

                                function recenterCycle() {
                                    // Move to the identical row in the middle copy after scrolling settles.
                                    if (cycleStart > 0 && wallpaperIndex >= 0 && currentIndex !== cycleStart + wallpaperIndex)
                                        selectWallpaper(wallpaperIndex);
                                }

                                function stepWallpaper(direction: int) {
                                    if (wallpaperCount < 2)
                                        return;
                                    if (wallpaperIndex < 0) {
                                        selectWallpaper(direction < 0 ? wallpaperCount - 1 : 0);
                                        return;
                                    }
                                    if (currentIndex + direction < 0 || currentIndex + direction >= count)
                                        recenterCycle();
                                    currentIndex += direction;
                                }

                                width: parent.width
                                height: parent.height - searchIndicator.height - 4
                                clip: true
                                displayMarginBeginning: extraDisplayMargin
                                displayMarginEnd: extraDisplayMargin
                                model: cycleStart === 0 ? root.filteredWallpapers : Array.from({
                                    length: wallpaperCount + 2 * cycleStart
                                }, (_, slot) => root.filteredWallpapers[slot % wallpaperCount])
                                focus: false
                                highlight: null
                                highlightRangeMode: ListView.StrictlyEnforceRange
                                preferredHighlightBegin: centerInset
                                preferredHighlightEnd: centerInset + slotHeight
                                highlightMoveDuration: 220
                                highlightMoveVelocity: -1
                                highlightResizeDuration: 220
                                snapMode: ListView.SnapToItem
                                keyNavigationEnabled: false
                                interactive: !root.closingAfterApply
                                onMovementEnded: recenterCycle()

                                Timer {
                                    id: cycleRecenter
                                    interval: 250
                                    onTriggered: if (!listView.moving)
                                        listView.recenterCycle()
                                }

                                add: Transition {
                                    ParallelAnimation {
                                        NumberAnimation {
                                            property: "opacity"
                                            from: 0
                                            to: 1
                                            duration: 180
                                            easing.type: Easing.OutCubic
                                        }
                                        NumberAnimation {
                                            property: "scale"
                                            from: 0.7
                                            to: 1
                                            duration: 180
                                            easing.type: Easing.OutCubic
                                        }
                                        NumberAnimation {
                                            property: "x"
                                            from: 30
                                            to: 0
                                            duration: 180
                                            easing.type: Easing.OutCubic
                                        }
                                    }
                                }

                                addDisplaced: Transition {
                                    ParallelAnimation {
                                        NumberAnimation {
                                            property: "y"
                                            duration: 200
                                            easing.type: Easing.OutCubic
                                        }
                                        NumberAnimation {
                                            property: "scale"
                                            duration: 200
                                            easing.type: Easing.OutCubic
                                        }
                                        NumberAnimation {
                                            property: "opacity"
                                            duration: 200
                                            easing.type: Easing.OutCubic
                                        }
                                    }
                                }

                                remove: Transition {
                                    ParallelAnimation {
                                        NumberAnimation {
                                            property: "opacity"
                                            from: 1
                                            to: 0
                                            duration: 150
                                            easing.type: Easing.InCubic
                                        }
                                        NumberAnimation {
                                            property: "scale"
                                            from: 1
                                            to: 0.7
                                            duration: 150
                                            easing.type: Easing.InCubic
                                        }
                                    }
                                }

                                removeDisplaced: Transition {
                                    ParallelAnimation {
                                        NumberAnimation {
                                            property: "y"
                                            duration: 200
                                            easing.type: Easing.OutCubic
                                        }
                                        NumberAnimation {
                                            property: "scale"
                                            duration: 200
                                            easing.type: Easing.OutCubic
                                        }
                                        NumberAnimation {
                                            property: "opacity"
                                            duration: 200
                                            easing.type: Easing.OutCubic
                                        }
                                    }
                                }

                                onCurrentIndexChanged: {
                                    if (currentIndex >= 0 && currentIndex !== cycleStart + wallpaperIndex)
                                        cycleRecenter.restart();
                                }

                                onWallpaperIndexChanged: {
                                    if (!isInitialized)
                                        return;

                                    if (suppressApply || root.isClearingSearch)
                                        return;

                                    if (root.selectedIndex === -2)
                                        return;

                                    if (wallpaperIndex >= 0) {
                                        root.selectedIndex = wallpaperIndex;
                                        root.applyWallpaper(root.filteredWallpapers[wallpaperIndex].path);
                                    }
                                }

                                header: Item {
                                    width: listView.width
                                    height: listView.centerInset
                                }

                                footer: Item {
                                    width: listView.width
                                    height: listView.centerInset
                                }

                                delegate: Item {
                                    id: delegateItem

                                    property string wallpaperPath: modelData.path
                                    property string thumbnailPath: modelData.thumb
                                    // Track the animated scroll position between selections.
                                    readonly property real offset: (y - listView.contentY - listView.centerInset) / listView.slotHeight
                                    readonly property real distance: Math.abs(offset)
                                    readonly property real artworkZoom: Math.max(1.10, 1.24 - distance * 0.12)
                                    readonly property real artworkPan: Math.max(-1, Math.min(1, offset))
                                    property var colorsList: ["#a9b665", "#7daea3", "#d8a657", "#cc241d", "#1d2021", "#ebdbb2"]
                                    readonly property var displayColors: wallpaperPath === root.lastWallpaperPath ? [pickerTheme.accent, pickerTheme.secondary, pickerTheme.tertiary, pickerTheme.error, pickerTheme.bg, pickerTheme.fg] : colorsList

                                    width: listView.width
                                    height: listView.slotHeight

                                    FileView {
                                        id: colorReader

                                        path: "file://" + thumbnailPath.replace(/\.jpg$/, ".json")
                                        onLoaded: {
                                            try {
                                                var textVal = colorReader.text().trim();
                                                if (textVal.length === 0)
                                                    return;

                                                var data = JSON.parse(textVal);
                                                if (data && data.colors) {
                                                    var c = data.colors;
                                                    delegateItem.colorsList = [c.primary ? c.primary.default.color : "#a9b665", c.secondary ? c.secondary.default.color : "#7daea3", c.tertiary ? c.tertiary.default.color : "#d8a657", c.error ? c.error.default.color : "#cc241d", c.surface ? c.surface.default.color : "#1d2021", c.on_surface ? c.on_surface.default.color : "#ebdbb2"];
                                                }
                                            } catch (e) {}
                                        }
                                    }

                                    Item {
                                        id: depthCard

                                        width: parent.width
                                        height: listView.cardHeight
                                        y: (parent.height - height) / 2 + Math.sign(delegateItem.offset) * listView.cardCenter(delegateItem.distance) - delegateItem.offset * listView.slotHeight
                                        // Anchor the scale at the left edge so the smaller cards keep tucking in.
                                        transformOrigin: Item.Left
                                        x: win.centerCardShift * Math.max(0, 1 - delegateItem.distance) + 34 * Math.min(delegateItem.distance, 1) - 11 * Math.max(0, Math.min(delegateItem.distance, listView.outerCardDistance) - 1)
                                        scale: listView.cardScale(delegateItem.distance)
                                        opacity: Math.max(0, Math.min(1 - delegateItem.distance * 0.15, listView.outerCardDistance + 1 - delegateItem.distance))

                                        Rectangle {
                                            id: previewRect

                                            width: listView.cardWidth
                                            height: parent.height
                                            anchors.left: parent.left
                                            anchors.leftMargin: 12
                                            anchors.verticalCenter: parent.verticalCenter
                                            color: pickerTheme.bg
                                            clip: true

                                            Rectangle {
                                                anchors.fill: parent
                                                color: "transparent"
                                                border.width: index === listView.currentIndex ? 3 : 0
                                                border.color: root.activeTrack === 0 ? pickerTheme.accent : Qt.alpha(pickerTheme.accent, 0.55)
                                                z: 2
                                            }

                                            PreviewImage {
                                                anchors.centerIn: parent
                                                anchors.horizontalCenterOffset: delegateItem.artworkPan * (width - parent.width) * 0.45
                                                anchors.verticalCenterOffset: -delegateItem.artworkPan * (height - parent.height) * 0.45
                                                width: parent.width * delegateItem.artworkZoom
                                                height: parent.height * delegateItem.artworkZoom
                                                source: "file://" + ((index === listView.currentIndex ? thumbnails.pathFor(styleModel.selection.palette) : "") || thumbnailPath)
                                            }

                                            Rectangle {
                                                id: videoIndicator

                                                width: 38
                                                height: 16
                                                radius: 4
                                                color: "#d32f2f"
                                                opacity: 0.9
                                                border.width: 1
                                                border.color: "#30ffffff"
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                anchors.margins: 6
                                                z: 3
                                                visible: delegateItem.wallpaperPath.endsWith(".mp4") || delegateItem.wallpaperPath.endsWith(".webm")

                                                Row {
                                                    anchors.centerIn: parent
                                                    spacing: 3
                                                    Text {
                                                        text: "●"
                                                        color: "#ffffff"
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 6
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                    Text {
                                                        text: "LIVE"
                                                        color: "#ffffff"
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 7
                                                        font.bold: true
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }
                                            }

                                            Rectangle {
                                                width: parent.width
                                                height: 18
                                                anchors.bottom: parent.bottom
                                                color: delegateItem.displayColors[4]
                                                opacity: 0.85

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: {
                                                        var parts = delegateItem.wallpaperPath.split("/");
                                                        var filename = parts[parts.length - 1];
                                                        return filename.replace(/\.[^/.]+$/, "");
                                                    }
                                                    color: delegateItem.displayColors[5]
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 8
                                                    elide: Text.ElideRight
                                                    width: parent.width - 12
                                                    horizontalAlignment: Text.AlignHCenter
                                                    renderType: Text.NativeRendering
                                                }
                                            }
                                        }

                                        Column {
                                            id: colorColumn

                                            anchors.left: previewRect.right
                                            anchors.leftMargin: 8
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 5

                                            Repeater {
                                                model: delegateItem.displayColors.slice(0, 5)

                                                delegate: Rectangle {
                                                    width: 16
                                                    height: 16
                                                    color: modelData
                                                    border.width: 1
                                                    border.color: "#30ffffff"
                                                }
                                            }
                                        }

                                        MouseArea {
                                            anchors.left: previewRect.left
                                            anchors.right: colorColumn.right
                                            anchors.top: previewRect.top
                                            anchors.bottom: previewRect.bottom
                                            cursorShape: Qt.PointingHandCursor
                                            enabled: !root.closingAfterApply
                                            onClicked: {
                                                root.activeTrack = 0;
                                                listView.currentIndex = index;
                                            }
                                            onDoubleClicked: {
                                                listView.currentIndex = index;
                                                root.confirmWallpaper(delegateItem.wallpaperPath);
                                            }
                                        }
                                    }
                                }
                            }

                            // Search query indicator
                            Rectangle {
                                id: searchIndicator
                                width: parent.width
                                height: root.searchQuery !== "" ? 24 : 0
                                color: "transparent"
                                clip: true

                                Behavior on height {
                                    NumberAnimation {
                                        duration: 150
                                        easing.type: Easing.OutCubic
                                    }
                                }

                                Text {
                                    anchors.centerIn: parent
                                    text: root.searchQuery
                                    color: pickerTheme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 9
                                    opacity: 0.7
                                    elide: Text.ElideRight
                                    width: parent.width - 16
                                    horizontalAlignment: Text.AlignHCenter

                                    Behavior on opacity {
                                        NumberAnimation {
                                            duration: 120
                                        }
                                    }
                                }
                            }
                        }

                        ThemeArc {
                            id: familyArc

                            x: mainLayout.x + mainLayout.width - 9
                            z: 1
                            width: 112
                            height: parent.height
                            centerY: slideContent.wallpaperCenter
                            radius: 450
                            shown: root.themesVisible && !!root.selectedWallpaper
                            revealDuration: 130
                            closeDuration: 95
                            slideOffset: 48
                            enabled: styleModel.stateReady && !root.closingAfterApply
                            label: "Family"
                            choices: styleModel.families.map(family => ({
                                        label: family.name,
                                        palette: styleModel.paletteForFamily(family)
                                    }))
                            currentIndex: styleModel.familyIndex
                            active: root.activeTrack === 1
                            accent: pickerTheme.accent
                            foreground: pickerTheme.fg
                            background: pickerTheme.bg
                            previews: thumbnails
                            onChoiceClicked: index => {
                                root.activeTrack = 1;
                                styleModel.selectFamily(index);
                            }
                            onStepped: direction => {
                                root.activeTrack = 1;
                                root.stepTrack(1, direction);
                            }
                        }

                        ThemeArc {
                            id: variantArc

                            x: familyArc.x + 141
                            z: 0
                            width: 118
                            height: parent.height
                            centerY: slideContent.wallpaperCenter
                            radius: 535
                            reach: height * 0.47
                            maxVisible: 9
                            thumbnailSize: 90
                            shown: root.childTrackVisible && !!root.selectedWallpaper && styleModel.styled
                            revealDuration: 140
                            closeDuration: 95
                            slideOffset: 48
                            enabled: styleModel.stateReady && !root.closingAfterApply
                            label: "Variant"
                            groupKey: styleModel.families[styleModel.familyIndex].name
                            choices: styleModel.variants.map(palette => ({
                                        label: styleModel.variantLabel(palette),
                                        palette: palette
                                    }))
                            currentIndex: styleModel.variantIndex
                            active: root.activeTrack === 2
                            accent: pickerTheme.accent
                            foreground: pickerTheme.fg
                            background: pickerTheme.bg
                            previews: thumbnails
                            onChoiceClicked: index => {
                                root.activeTrack = 2;
                                styleModel.selectVariant(index);
                            }
                            onStepped: direction => {
                                root.activeTrack = 2;
                                root.stepTrack(2, direction);
                            }
                        }
                        Text {
                            x: 16
                            y: 6
                            width: 240
                            visible: text !== ""
                            text: root.applyError || styleModel.error
                            color: pickerTheme.error
                            font.family: "FiraCode Nerd Font"
                            font.pixelSize: 9
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }

    PanelWindow {
        id: strengthWin
        readonly property bool strengthShown: !!root.launchScreen && root.childTrackVisible && !!root.selectedWallpaper && styleModel.styled
        screen: root.launchScreen
        visible: strengthShown || strengthControl.opacity > 0
        color: "transparent"
        focusable: false
        exclusionMode: PanelWindow.ExclusionMode.Ignore
        WlrLayershell.namespace: "wallpaper_style_strength"
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        implicitWidth: strengthControl.implicitWidth
        implicitHeight: strengthControl.implicitHeight

        anchors {
            right: true
        }

        StrengthSlider {
            id: strengthControl

            anchors.fill: parent
            enabled: styleModel.stateReady && !root.closingAfterApply
            opacity: strengthWin.strengthShown ? 1 : 0
            transform: Translate {
                x: strengthControl.implicitWidth * (1 - strengthControl.opacity)
            }
            Behavior on opacity {
                NumberAnimation {
                    duration: strengthWin.strengthShown ? 130 : 95
                    easing.type: strengthWin.strengthShown ? Easing.OutCubic : Easing.InCubic
                }
            }
            strength: styleModel.selection.strength
            backgroundColor: pickerTheme.bg
            accent: pickerTheme.accent
            onStrengthMoved: value => styleModel.setStrength(value)
        }
    }
}
