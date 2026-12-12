import QtQuick
import QtQuick.Controls.Basic as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

ShellRoot {
    id: root
    readonly property string executable: Quickshell.env("APOS_STASH_COMMAND") || decodeURIComponent(Qt.resolvedUrl("gallery_backend").toString().replace(/^file:\/\//, ""))
    readonly property string fontFamily: "FiraCode Nerd Font"
    readonly property string stateDirectory: Quickshell.env("WALLPAPER_STASH_STATE") || (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/apos/wallpaper-stash"
    property bool preferencesReady: false
    property string savedPreferences: ""
    property string screenName: Quickshell.env("QS_STASH_SCREEN")
    readonly property var galleryScreen: Quickshell.screens.find(screen => screen.name === screenName) ?? Quickshell.screens[0]
    property string query: ""
    property string album: ""
    property bool showNsfw: false
    property bool showUnrated: false
    property bool onlyFavorites: false
    property bool onlyAvatars: false
    property bool semantic: false
    property var albums: []
    property var history: []
    property var pending: null
    property var request: null
    property int revision: 0
    property int loaded: 0
    property int assetCount: -1
    property bool reviewReady: false
    property bool more: false
    property bool refreshPending: false
    readonly property bool searching: !preferencesReady || searchDelay.running || (pending !== null && pending.offset === 0) || (listProcess.running && request !== null && request.offset === 0 && !request.refresh)
    property string message: ""
    property bool messageError: false
    property var board: null
    property var selectedForTrash: null
    property var missing: ({})
    property var thumbBatchKeys: []
    property string activeRatingKey: ""
    signal closeRequested
    signal resultsChanged
    signal ratingMenuRequested(var anchorItem, var record)
    signal tipRequested(var targetItem, string label, string badge, int delayMs)
    signal tipDismissed(var targetItem)
    signal tipsCleared
    property string runningAction: ""
    property var actionRecord: null
    property bool quitAfterEdit: false
    readonly property bool editingAssets: runningAction === "trash" || runningAction === "mark-nsfw" || runningAction === "mark-safe"

    Theme {
        id: theme
    }

    IpcHandler {
        target: "stash_gallery"
        function close(): void {
            root.closeRequested();
        }
        function refresh(): void {
            root.refreshAssets();
        }
    }

    Component.onCompleted: {
        if (!screenName)
            screenName = Hyprland.focusedMonitor?.name || Quickshell.screens[0]?.name || "";
    }

    FileView {
        id: preferences
        path: root.stateDirectory + "/gallery-preferences.json"
        printErrors: false
        atomicWrites: true
        blockWrites: true
        onLoaded: root.restorePreferences(text())
        onLoadFailed: root.restorePreferences("")
        onSaved: root.savedPreferences = root.preferencesText()
        onSaveFailed: root.showMessage("Could not save gallery preferences", true)
    }

    function restorePreferences(text) {
        if (preferencesReady)
            return;
        if (text) {
            try {
                const stored = JSON.parse(text);
                query = typeof stored.query === "string" ? stored.query.slice(0, 240) : "";
                album = typeof stored.album === "string" ? stored.album : "";
                showNsfw = typeof stored.nsfw === "boolean" ? stored.nsfw : stored.sensitive === true;
                showUnrated = stored.unrated === true;
                onlyFavorites = stored.favorites === true;
                onlyAvatars = stored.avatars === true;
                semantic = query.length > 0 && stored.semantic === true;
            } catch (error) {}
        }
        savedPreferences = preferencesText();
        preferencesReady = true;
        reload(false);
    }

    function preferencesText() {
        return JSON.stringify({
            query: query,
            album: album,
            nsfw: showNsfw,
            unrated: showUnrated,
            favorites: onlyFavorites,
            avatars: onlyAvatars,
            semantic: semantic
        });
    }

    function savePreferences() {
        if (!preferencesReady)
            return;
        const text = preferencesText();
        if (text === savedPreferences)
            return;
        preferences.setText(text + "\n");
    }

    function dismiss() {
        if (selectedForTrash)
            selectedForTrash = null;
        else
            closeRequested();
    }

    function fileUrl(path) {
        return path ? "file://" + path.split("/").map(encodeURIComponent).join("/") : "";
    }

    function canDirectFallback(path) {
        return /\.(jpe?g|png|webp|gif|bmp)$/i.test(path || "");
    }

    function openInViewer(record) {
        if (record.path) {
            tipsCleared();
            Quickshell.execDetached(["/run/current-system/sw/bin/apos", "view", "image", record.path, String(record.width || 0), String(record.height || 0), galleryScreen?.name ?? ""]);
            closeRequested();
        }
    }

    function showMessage(text, error) {
        message = text || "";
        messageError = error;
    }

    function cancelThumbs() {
        thumbDelay.stop();
        missing = ({});
        thumbBatchKeys = [];
        if (thumbProcess.running)
            thumbProcess.running = false;
    }

    function reload(remember) {
        if (!preferencesReady)
            return;
        savePreferences();
        tipsCleared();
        cancelThumbs();
        revision++;
        loaded = 0;
        more = false;
        pending = {
            offset: 0,
            remember: remember,
            revision: revision
        };
        startList();
    }

    function refreshAssets() {
        refreshPending = true;
        startList();
    }

    function loadMore() {
        if (more && !editingAssets && !listProcess.running && !pending && !refreshPending && loaded > 0) {
            pending = {
                offset: loaded,
                remember: false,
                revision: revision
            };
            startList();
        }
    }

    function startList() {
        if (!preferencesReady || listProcess.running || searchDelay.running || editingAssets)
            return;
        if (pending) {
            request = pending;
        } else if (refreshPending) {
            request = {
                offset: 0,
                remember: false,
                revision: revision,
                refresh: true,
                limit: loaded
            };
        } else {
            return;
        }
        if (request.offset === 0)
            refreshPending = false;
        pending = null;
        const args = {
            query: query,
            album: album,
            favorites: onlyFavorites,
            avatars: onlyAvatars,
            nsfw: showNsfw,
            unrated: showUnrated,
            semantic: semantic,
            offset: request.offset,
            limit: request.limit,
            remember: request.remember
        };
        listProcess.command = [executable, "gallery", "list", JSON.stringify(args)];
        listProcess.running = true;
    }

    function acceptList() {
        if (request.revision !== revision)
            return;
        try {
            const page = JSON.parse(listOut.text);
            more = page.more;
            loaded = request.offset + page.items.length;
            if (request.offset === 0) {
                if (typeof page.total === "number")
                    assetCount = page.total;
                reviewReady = page.review === true;
                albums = page.albums;
                history = page.history;
                if (!request.refresh && (page.status || messageError))
                    showMessage(page.status || "", false);
                if (board)
                    board.replace(page.items, request.refresh === true);
                if (!request.refresh)
                    resultsChanged();
            } else if (board) {
                board.append(page.items);
            }
        } catch (error) {
            showMessage("Could not read Stash results", true);
        }
    }

    function submit(text) {
        searchDelay.stop();
        query = text.trim();
        semantic = query.length > 0;
        reload(semantic);
    }

    function askThumbnail(key) {
        if (!missing[key]) {
            missing[key] = true;
            if (!thumbProcess.running && !thumbDelay.running)
                thumbDelay.start();
        }
    }

    function makeThumbs() {
        if (!board || thumbProcess.running)
            return;
        // Prioritize visible non-hidden cards closest to the viewport start.
        const candidates = Object.keys(missing).filter(key => board.active[key] && board.active[key].thumb == null).sort((left, right) => {
            const leftHidden = board.active[left].previewHidden ? 1 : 0;
            const rightHidden = board.active[right].previewHidden ? 1 : 0;
            if (leftHidden !== rightHidden)
                return leftHidden - rightHidden;
            return board.distanceToViewportStart(left) - board.distanceToViewportStart(right);
        });
        const batch = candidates.slice(0, 12);
        const remaining = ({});
        for (let i = 12; i < candidates.length; i++)
            remaining[candidates[i]] = true;
        missing = remaining;
        if (batch.length === 0) {
            thumbBatchKeys = [];
            return;
        }
        thumbBatchKeys = batch;
        thumbProcess.command = [executable, "gallery", "thumbs"].concat(batch);
        thumbProcess.running = true;
    }

    function act(action, record) {
        if (actionProcess.running)
            return;
        runningAction = action;
        actionRecord = record;
        if (editingAssets) {
            revision++;
            if (pending)
                pending = pending.offset === 0 ? Object.assign({}, pending, {
                    revision: revision
                }) : null;
            tipsCleared();
            if (action === "trash")
                showMessage("Moving to Trash…", false);
            if (action === "trash" || (action === "mark-nsfw" && !showNsfw))
                board?.removeCard(record.key);
        }
        actionProcess.command = [executable, "gallery", action, record.key];
        actionProcess.running = true;
    }

    Timer {
        id: searchDelay
        interval: 155
        onTriggered: root.reload(false)
    }

    Timer {
        id: thumbDelay
        interval: 25
        onTriggered: root.makeThumbs()
    }

    Timer {
        id: watchRetry
        interval: 1500
        onTriggered: watchProcess.running = true
    }

    Timer {
        interval: 3000
        repeat: true
        running: root.preferencesReady && !watchProcess.running
        onTriggered: root.refreshAssets()
    }

    Process {
        id: watchProcess
        command: [root.executable, "gallery", "watch"]
        running: root.preferencesReady
        stdout: SplitParser {
            onRead: line => {
                if (line === "changed")
                    root.refreshAssets();
            }
        }
        onExited: (code, status) => {
            root.refreshAssets();
            if (code !== 2)
                watchRetry.restart();
        }
    }

    Process {
        id: listProcess
        stdout: StdioCollector {
            id: listOut
        }
        stderr: StdioCollector {
            id: listErr
        }
        onExited: (code, status) => {
            if (code === 0)
                root.acceptList();
            else if (root.request.revision === root.revision)
                root.showMessage(listErr.text.trim() || "Could not load Stash", true);
            Qt.callLater(root.startList);
        }
    }

    Process {
        id: thumbProcess
        stdout: SplitParser {
            onRead: line => {
                if (!root.board || !line)
                    return;
                try {
                    const thumb = JSON.parse(line);
                    if (!root.thumbBatchKeys.includes(thumb.key))
                        return;
                    delete root.missing[thumb.key];
                    root.thumbBatchKeys = root.thumbBatchKeys.filter(k => k !== thumb.key);
                    if (thumb.missing) {
                        root.board.removeCard(thumb.key, false);
                        root.refreshAssets();
                    } else {
                        root.board.acceptThumb(thumb.key, thumb.path);
                    }
                } catch (error) {}
            }
        }
        onExited: (code, status) => {
            if (root.board) {
                if (code !== 0 && root.thumbBatchKeys.length > 0) {
                    for (const failedKey of root.thumbBatchKeys) {
                        if (root.board.active[failedKey] && root.board.active[failedKey].thumb == null)
                            root.board.acceptThumb(failedKey, "");
                    }
                }
                root.thumbBatchKeys = [];
                // Refill from the live viewport instead of accumulating requests
                // for images that are no longer visible.
                for (const key of Object.keys(root.board.active))
                    if (root.board.active[key].thumb == null)
                        root.missing[key] = true;
                if (Object.keys(root.missing).length > 0)
                    thumbDelay.restart();
            } else {
                root.thumbBatchKeys = [];
            }
        }
    }

    Process {
        id: actionProcess
        stdout: StdioCollector {
            id: actionOut
        }
        stderr: StdioCollector {
            id: actionErr
        }
        onExited: (code, status) => {
            const action = root.runningAction;
            const changedAssets = root.editingAssets;
            root.runningAction = "";
            if (root.quitAfterEdit) {
                Qt.quit();
                return;
            }
            if (code !== 0) {
                root.showMessage(actionErr.text.trim() || "Stash action failed", true);
                if (changedAssets)
                    root.refreshAssets();
            } else if (action === "set" || action === "copy") {
                root.showMessage(action === "set" ? "Wallpaper set" : "Copied to ~/Pictures/Wallpapers", false);
            } else if (action === "favorite" && root.board && !root.onlyFavorites) {
                root.board.setFavorite(root.actionRecord.favorite_key, !root.actionRecord.favorite);
            } else if (action === "trash") {
                root.showMessage(actionOut.text.trim() === "already-missing" ? "File is already gone" : "Moved to Trash", false);
            } else if (changedAssets) {
                root.board?.active[root.actionRecord.key]?.animateRating();
                root.showMessage(action === "mark-safe" ? "Moved to the safe folder" : "Moved to the NSFW folder", false);
            }
            if (code === 0)
                root.refreshAssets();
        }
    }

    Variants {
        model: root.galleryScreen ? [root.galleryScreen] : []

        delegate: PanelWindow {
            id: panel
            required property var modelData
            readonly property bool horizontal: theme.floatingMode
            readonly property int edgeInset: 2
            readonly property int endInset: Math.max(0, Math.round((horizontal ? modelData?.width ?? 0 : modelData?.height ?? 0) * 0.03) - edgeInset)
            property real slide: 1
            property bool closing: false
            property string attachedScreen: ""

            function notifyBar(method) {
                if (attachedScreen)
                    Quickshell.execDetached(["quickshell", "-c", "bar", "ipc", "call", "bar", method, attachedScreen]);
            }

            function closePanel() {
                if (closing)
                    return;
                closing = true;
                root.savePreferences();
                enter.stop();
                leave.start();
            }

            screen: modelData ?? null
            anchors {
                top: true
                left: true
                right: panel.horizontal
                bottom: !panel.horizontal
            }
            margins {
                top: panel.horizontal ? 19 : panel.edgeInset
                left: panel.horizontal ? panel.edgeInset : 23
                right: panel.horizontal ? panel.edgeInset : 0
                bottom: panel.horizontal ? 0 : panel.edgeInset
            }
            implicitWidth: Math.round((modelData?.width ?? 0) * 0.25) + 1
            implicitHeight: Math.round((modelData?.height ?? 0) * 0.30) + 1
            exclusionMode: PanelWindow.ExclusionMode.Ignore
            color: "transparent"
            focusable: true
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.namespace: horizontal ? "quickshell-attached-top" : "quickshell-attached"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

            mask: Region {
                item: viewport
            }

            Component.onCompleted: {
                attachedScreen = modelData?.name || "";
                notifyBar("stashOpen");
                enter.start();
            }
            Component.onDestruction: notifyBar("stashClose")

            Connections {
                target: root
                function onCloseRequested() {
                    panel.closePanel();
                }
            }

            NumberAnimation {
                id: enter
                target: panel
                property: "slide"
                to: 0
                duration: 185
                easing.type: Easing.OutCubic
            }

            NumberAnimation {
                id: leave
                target: panel
                property: "slide"
                to: 1
                duration: 145
                easing.type: Easing.InCubic
                onFinished: {
                    panel.notifyBar("stashClose");
                    panel.attachedScreen = "";
                    if (root.editingAssets)
                        root.quitAfterEdit = true;
                    else
                        Qt.quit();
                }
            }

            HyprlandFocusGrab {
                windows: [panel]
                active: panel.visible && !panel.closing
                onCleared: panel.closePanel()
            }

            Bar.BarAttachment {
                id: barAttachment
                screenName: panel.modelData.name
            }

            Repeater {
                model: barAttachment.expanded ? 2 : 0

                Rectangle {
                    required property int index
                    readonly property real span: (panel.endInset + 1) * (1 - panel.slide)
                    readonly property real alongEdge: index === 0 ? panel.endInset + 1 - span : panel.endInset + (panel.horizontal ? viewport.width : viewport.height) - 1

                    x: panel.horizontal ? alongEdge : 0
                    y: panel.horizontal ? 0 : alongEdge
                    width: panel.horizontal ? span : 1
                    height: panel.horizontal ? 1 : span
                    color: theme.accent
                    opacity: 1 - panel.slide
                }
            }

            Item {
                id: viewport
                x: panel.horizontal ? panel.endInset : 1
                y: panel.horizontal ? 1 : panel.endInset
                width: panel.width - (panel.horizontal ? 2 * panel.endInset : 1)
                height: panel.height - (panel.horizontal ? 1 : 2 * panel.endInset)
                clip: true

                Rectangle {
                    id: panelRoot
                    anchors.fill: parent
                    anchors.leftMargin: !panel.horizontal && barAttachment.expanded ? -1 : 0
                    anchors.topMargin: panel.horizontal && barAttachment.expanded ? -1 : 0
                    color: theme.popupBgColor
                    enabled: !panel.closing
                    opacity: 1 - panel.slide * 0.45
                    transform: Translate {
                        x: panel.horizontal ? 0 : -panel.slide * viewport.width
                        y: panel.horizontal ? -panel.slide * viewport.height : 0
                    }
                    Keys.onEscapePressed: root.dismiss()
                    border.width: 1
                    border.color: theme.accent
                    radius: 0
                    antialiasing: false

                    Connections {
                        target: root
                        function onRatingMenuRequested(anchorItem, record) {
                            ratingMenu.openFor(anchorItem, record);
                        }
                        function onTipRequested(targetItem, label, badge, delayMs) {
                            galleryTooltip.showFor(targetItem, label, badge, delayMs);
                        }
                        function onTipDismissed(targetItem) {
                            galleryTooltip.hideFor(targetItem);
                        }
                        function onTipsCleared() {
                            galleryTooltip.clearNow();
                        }
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 6
                        spacing: 4

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 4

                            Controls.TextField {
                                id: search
                                Layout.fillWidth: true
                                Layout.preferredHeight: 26
                                enabled: root.preferencesReady
                                text: root.query
                                focus: true
                                selectByMouse: true
                                hoverEnabled: true
                                placeholderText: root.assetCount < 0 ? "Search stash" : "Search stash from " + root.assetCount + " assets"
                                placeholderTextColor: Qt.alpha(theme.fg, 0.58)
                                color: theme.fg
                                selectionColor: theme.accent
                                selectedTextColor: theme.bg
                                font.family: root.fontFamily
                                font.pixelSize: 11
                                leftPadding: 21
                                rightPadding: clearSearch.visible ? 23 : 4
                                topPadding: 0
                                bottomPadding: 1
                                maximumLength: 240
                                background: Item {
                                    Rectangle {
                                        anchors.fill: parent
                                        color: Qt.alpha(theme.accent, search.activeFocus ? 0.085 : 0.025)
                                        Behavior on color {
                                            ColorAnimation {
                                                duration: 160
                                            }
                                        }
                                    }

                                    Rectangle {
                                        anchors {
                                            left: parent.left
                                            right: parent.right
                                            bottom: parent.bottom
                                        }
                                        height: 1
                                        color: Qt.alpha(theme.accent, 0.30)
                                    }

                                    Item {
                                        anchors {
                                            left: parent.left
                                            right: parent.right
                                            bottom: parent.bottom
                                        }
                                        height: 2
                                        clip: true

                                        Rectangle {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            width: search.activeFocus ? parent.width : 0
                                            height: 1
                                            y: 1
                                            color: Qt.alpha(theme.accent, 0.75)
                                            Behavior on width {
                                                NumberAnimation {
                                                    duration: 185
                                                    easing.type: Easing.OutCubic
                                                }
                                            }
                                        }

                                        Rectangle {
                                            visible: root.searching
                                            width: parent.width * 0.32
                                            height: parent.height
                                            color: theme.accent
                                            NumberAnimation on x {
                                                running: root.searching
                                                from: -search.width * 0.32
                                                to: search.width
                                                loops: Animation.Infinite
                                                duration: 680
                                                easing.type: Easing.InOutSine
                                            }
                                        }
                                    }
                                }

                                Text {
                                    anchors {
                                        left: parent.left
                                        leftMargin: 4
                                        verticalCenter: parent.verticalCenter
                                    }
                                    text: "󰍉"
                                    color: theme.accent
                                    font.family: root.fontFamily
                                    font.pixelSize: 12
                                }

                                IconButton {
                                    id: clearSearch
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    visible: search.text.length > 0
                                    glyph: "󰅖"
                                    hint: "Clear search"
                                    onClicked: {
                                        root.submit("");
                                        search.forceActiveFocus();
                                    }
                                }

                                Keys.onEscapePressed: root.dismiss()
                                onTextEdited: {
                                    root.query = text;
                                    root.semantic = false;
                                    root.revision++;
                                    root.more = false;
                                    root.pending = null;
                                    searchDelay.restart();
                                }
                                onAccepted: root.submit(text)
                                onEnabledChanged: if (enabled)
                                    forceActiveFocus()
                                onHoveredChanged: {
                                    if (hovered && !clearSearch.hovered)
                                        root.tipRequested(search, "Visual search by description", "Enter", 550);
                                    else
                                        root.tipDismissed(search);
                                }
                                Component.onCompleted: if (enabled)
                                    forceActiveFocus()
                            }

                            IconButton {
                                id: headerButton
                                glyph: "󰈶"
                                hint: "Gallery filters & options"
                                marked: root.showNsfw || root.showUnrated || root.onlyFavorites || root.onlyAvatars || headerMenu.visible
                                onClicked: {
                                    root.tipsCleared();
                                    headerMenu.open();
                                }
                            }

                            GalleryMenu {
                                id: headerMenu
                                parent: headerButton
                                x: headerButton.width - width
                                y: headerButton.height + 2
                                width: 224
                                delegate: ActionItem {
                                    glyph: "󰋚"
                                }

                                ActionItem {
                                    glyph: root.showNsfw ? "󰈈" : "󰈉"
                                    text: "Show NSFW"
                                    hint: "Display sensitive NSFW images"
                                    checkable: true
                                    checked: root.showNsfw
                                    onTriggered: {
                                        root.showNsfw = checked;
                                        if (!checked)
                                            masonry.replace([]);
                                        root.reload(false);
                                    }
                                }

                                ActionItem {
                                    glyph: "󰋗"
                                    text: "Show unrated previews"
                                    hint: "Display unrated & unindexed images (may be NSFW)"
                                    checkable: true
                                    checked: root.showUnrated
                                    onTriggered: {
                                        root.showUnrated = checked;
                                        if (!checked)
                                            masonry.replace([]);
                                        root.reload(false);
                                    }
                                }

                                ActionItem {
                                    glyph: "󰃀"
                                    text: "Bookmarks only"
                                    hint: "Filter to bookmarked wallpapers"
                                    checkable: true
                                    checked: root.onlyFavorites
                                    onTriggered: {
                                        root.onlyFavorites = checked;
                                        root.reload(false);
                                    }
                                }

                                ActionItem {
                                    glyph: "󰀄"
                                    text: "Avatars only"
                                    hint: "Filter to portrait & square images"
                                    checkable: true
                                    checked: root.onlyAvatars
                                    onTriggered: {
                                        root.onlyAvatars = checked;
                                        root.reload(false);
                                    }
                                }

                                GalleryMenu {
                                    id: recentMenu
                                    title: "Recent searches"
                                    width: 210
                                    enabled: root.history.length > 0
                                    Instantiator {
                                        model: root.history
                                        delegate: ActionItem {
                                            required property string modelData
                                            glyph: "󰍉"
                                            text: modelData
                                            onTriggered: root.submit(modelData)
                                        }
                                        onObjectAdded: (index, object) => recentMenu.insertItem(index, object)
                                        onObjectRemoved: (index, object) => recentMenu.removeItem(object)
                                    }
                                }

                                ActionItem {
                                    glyph: "󰅖"
                                    text: "Close"
                                    hint: "Close gallery"
                                    hintBadge: "Esc"
                                    onTriggered: root.closeRequested()
                                }
                            }
                        }

                        ListView {
                            id: chips
                            Layout.fillWidth: true
                            Layout.preferredHeight: 17
                            Layout.minimumWidth: 0
                            orientation: ListView.Horizontal
                            boundsBehavior: Flickable.StopAtBounds
                            clip: true
                            spacing: 6
                            model: [["", 0]].concat(root.album && !root.albums.some(entry => entry[0] === root.album) ? [[root.album, 0]] : []).concat(root.albums)

                            WheelHandler {
                                target: null
                                onWheel: event => {
                                    const delta = event.pixelDelta.y || event.angleDelta.y;
                                    if (delta && chips.contentWidth > chips.width) {
                                        root.tipsCleared();
                                        chips.contentX = Math.max(0, Math.min(chips.contentWidth - chips.width, chips.contentX - delta * 1.15));
                                        event.accepted = true;
                                    }
                                }
                            }

                            delegate: Controls.Button {
                                id: chip
                                required property var modelData
                                readonly property string key: modelData[0]
                                readonly property int albumCount: modelData[1] || 0
                                readonly property bool selected: root.album === key
                                width: label.implicitWidth + 6
                                height: chips.height
                                topPadding: 0
                                bottomPadding: 1
                                horizontalPadding: 3
                                hoverEnabled: true
                                text: key ? "󰉏 " + key.split("/").pop().replace(/-/g, " ") : "󰋹 All"
                                contentItem: Text {
                                    id: label
                                    text: chip.text
                                    textFormat: Text.PlainText
                                    color: chip.selected || chip.hovered ? theme.accent : theme.fg_light
                                    font.family: root.fontFamily
                                    font.pixelSize: 10
                                    verticalAlignment: Text.AlignVCenter
                                }
                                background: Item {
                                    Rectangle {
                                        anchors {
                                            left: parent.left
                                            right: parent.right
                                            bottom: parent.bottom
                                        }
                                        visible: chip.selected || chip.activeFocus
                                        height: 1
                                        color: theme.accent
                                    }
                                }
                                onHoveredChanged: {
                                    if (hovered) {
                                        const tipLabel = key ? key.replace(/\//g, " / ").replace(/-/g, " ") : "All albums";
                                        const badge = albumCount > 0 ? String(albumCount) : "";
                                        root.tipRequested(chip, tipLabel, badge, 380);
                                    } else {
                                        root.tipDismissed(chip);
                                    }
                                }
                                onClicked: {
                                    root.tipsCleared();
                                    root.album = key;
                                    root.reload(false);
                                }
                            }
                        }

                        Item {
                            id: results
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true

                            Connections {
                                target: root
                                function onResultsChanged() {
                                    resultAnimation.restart();
                                }
                            }

                            ParallelAnimation {
                                id: resultAnimation
                                NumberAnimation {
                                    target: results
                                    property: "opacity"
                                    from: 0.5
                                    to: 1
                                    duration: 180
                                    easing.type: Easing.OutCubic
                                }
                                NumberAnimation {
                                    target: resultOffset
                                    property: "y"
                                    from: 5
                                    to: 0
                                    duration: 180
                                    easing.type: Easing.OutCubic
                                }
                            }
                            transform: Translate {
                                id: resultOffset
                            }

                            Masonry {
                                id: masonry
                                anchors.fill: parent
                                horizontal: panel.horizontal
                                card: thumbnailCard
                                Component.onCompleted: root.board = masonry
                                Component.onDestruction: if (root.board === masonry)
                                    root.board = null
                                onNearEnd: root.loadMore()
                                onThumbnailRequested: key => root.askThumbnail(key)
                            }

                            MouseArea {
                                anchors.fill: parent
                                z: 1
                                acceptedButtons: Qt.NoButton
                                onWheel: event => {
                                    root.tipsCleared();
                                    event.accepted = masonry.scrollWheel(event);
                                }
                            }

                            Column {
                                anchors.centerIn: parent
                                spacing: 5
                                opacity: masonry.records.length === 0 ? 1 : 0
                                visible: opacity > 0

                                Behavior on opacity {
                                    NumberAnimation {
                                        duration: 130
                                    }
                                }

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: root.searching ? "󰍉" : root.messageError ? "󰀪" : "󰋫"
                                    font.family: root.fontFamily
                                    font.pixelSize: 26
                                    color: root.messageError && !root.searching ? theme.error : theme.accent
                                }

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: root.searching ? (root.query ? "Searching…" : "Loading…") : root.messageError ? "Stash unavailable" : "No matching images"
                                    font.family: root.fontFamily
                                    font.pixelSize: 12
                                    color: theme.fg_light
                                }
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: text.length > 0
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            text: root.message
                            color: root.messageError ? theme.error : Qt.alpha(theme.fg, 0.65)
                            font.family: root.fontFamily
                            font.pixelSize: 10
                        }
                    }

                    GalleryMenu {
                        id: ratingMenu
                        parent: panelRoot
                        width: 148
                        property var targetRecord: null
                        readonly property string targetKey: targetRecord ? targetRecord.key : ""

                        function openFor(anchorItem, record) {
                            if (!anchorItem || !record)
                                return;
                            root.tipsCleared();
                            targetRecord = record;
                            root.activeRatingKey = record.key;
                            const pt = anchorItem.mapToItem(panelRoot, 0, 0);
                            const menuHeight = 48;
                            const clampedX = Math.max(6, Math.min(panelRoot.width - width - 6, pt.x + anchorItem.width - width));
                            const belowY = pt.y + anchorItem.height + 3;
                            const aboveY = pt.y - menuHeight - 3;
                            x = clampedX;
                            y = (belowY + menuHeight <= panelRoot.height - 6) ? belowY : Math.max(6, aboveY);
                            open();
                        }

                        onClosed: {
                            if (root.activeRatingKey === targetKey)
                                root.activeRatingKey = "";
                        }

                        ActionItem {
                            glyph: "󰕥"
                            text: "Mark safe"
                            hint: "Allow wallpaper & show preview"
                            checkable: true
                            checked: ratingMenu.targetRecord?.rating === "safe"
                            enabled: ratingMenu.targetRecord?.rating !== "safe"
                            onTriggered: {
                                if (ratingMenu.targetRecord)
                                    root.act("mark-safe", ratingMenu.targetRecord);
                            }
                        }
                        ActionItem {
                            glyph: "󰈉"
                            text: "Mark NSFW"
                            hint: "Hide behind NSFW filter"
                            checkable: true
                            checked: ratingMenu.targetRecord?.rating === "sensitive"
                            enabled: ratingMenu.targetRecord?.rating !== "sensitive"
                            onTriggered: {
                                if (ratingMenu.targetRecord)
                                    root.act("mark-nsfw", ratingMenu.targetRecord);
                            }
                        }
                    }

                    Rectangle {
                        id: trashOverlay
                        visible: opacity > 0
                        opacity: root.selectedForTrash !== null ? 1 : 0
                        enabled: root.selectedForTrash !== null
                        anchors.fill: parent
                        color: Qt.alpha(theme.bg_dark, 0.84)
                        z: 5000

                        Behavior on opacity {
                            NumberAnimation {
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }

                        onVisibleChanged: {
                            if (visible && root.selectedForTrash !== null)
                                trashConfirmModal.forceActiveFocus();
                            else if (!visible)
                                search.forceActiveFocus();
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: root.selectedForTrash = null
                        }

                        FocusScope {
                            id: trashConfirmModal
                            anchors.centerIn: parent
                            width: Math.min(340, parent.width - 20)
                            height: Math.min(parent.height - 20, trashModalLayout.implicitHeight + 24)
                            Keys.onEscapePressed: root.selectedForTrash = null
                            Keys.onReturnPressed: {
                                if (root.selectedForTrash) {
                                    root.act("trash", root.selectedForTrash);
                                    root.selectedForTrash = null;
                                }
                            }
                            Keys.onEnterPressed: {
                                if (root.selectedForTrash) {
                                    root.act("trash", root.selectedForTrash);
                                    root.selectedForTrash = null;
                                }
                            }

                            Rectangle {
                                anchors.fill: parent
                                color: theme.bg
                                border.width: 1
                                border.color: theme.error
                                radius: 0

                                MouseArea {
                                    anchors.fill: parent
                                }

                                ColumnLayout {
                                    id: trashModalLayout
                                    anchors {
                                        left: parent.left
                                        right: parent.right
                                        top: parent.top
                                        margins: 12
                                    }
                                    spacing: 10

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 10

                                        Rectangle {
                                            Layout.preferredWidth: 46
                                            Layout.preferredHeight: 46
                                            color: theme.bg_dark
                                            border.width: 1
                                            border.color: Qt.alpha(theme.fg, 0.16)
                                            clip: true

                                            Image {
                                                anchors.fill: parent
                                                asynchronous: true
                                                fillMode: Image.PreserveAspectCrop
                                                source: {
                                                    const rec = root.selectedForTrash;
                                                    if (!rec)
                                                        return "";
                                                    if (rec.thumb)
                                                        return root.fileUrl(rec.thumb);
                                                    if (root.canDirectFallback(rec.path))
                                                        return root.fileUrl(rec.path);
                                                    return "";
                                                }
                                            }
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 2

                                            Text {
                                                Layout.fillWidth: true
                                                text: "Move image to Trash?"
                                                color: theme.error
                                                font.family: root.fontFamily
                                                font.pixelSize: 12
                                                font.bold: true
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                elide: Text.ElideRight
                                                textFormat: Text.PlainText
                                                text: root.selectedForTrash ? root.selectedForTrash.title : ""
                                                color: theme.fg
                                                font.family: root.fontFamily
                                                font.pixelSize: 11
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                elide: Text.ElideRight
                                                textFormat: Text.PlainText
                                                text: root.selectedForTrash ? root.selectedForTrash.album : ""
                                                color: theme.fg_light
                                                font.family: root.fontFamily
                                                font.pixelSize: 9
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignRight
                                        spacing: 6

                                        Item {
                                            Layout.fillWidth: true
                                        }

                                        GalleryButton {
                                            text: "Cancel"
                                            hint: "Keep image in library"
                                            hintBadge: "Esc"
                                            onClicked: root.selectedForTrash = null
                                        }
                                        GalleryButton {
                                            text: "Move to Trash"
                                            glyph: "󰆴"
                                            hint: "Send file to desktop Trash"
                                            hintBadge: "Enter"
                                            danger: true
                                            onClicked: {
                                                if (root.selectedForTrash) {
                                                    root.act("trash", root.selectedForTrash);
                                                    root.selectedForTrash = null;
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Item {
                        id: galleryTooltip
                        z: 100000
                        enabled: false
                        property var anchorItem: null
                        property var pendingItem: null
                        property string labelText: ""
                        property string badgeText: ""
                        property string pendingLabel: ""
                        property string pendingBadge: ""
                        property bool showing: false
                        property real animOpacity: 0
                        property real animSlide: 3
                        property real targetX: 0
                        property real targetY: 0

                        visible: anchorItem !== null && (showing || animOpacity > 0) && labelText.length > 0

                        function updatePosition() {
                            if (!anchorItem || !anchorItem.parent)
                                return;
                            const pt = anchorItem.mapToItem(panelRoot, 0, 0);
                            const tipW = tipCard.implicitWidth;
                            const tipH = tipCard.implicitHeight;
                            const centeredX = Math.round(pt.x + (anchorItem.width - tipW) / 2);
                            targetX = Math.max(6, Math.min(panelRoot.width - tipW - 6, centeredX));
                            const belowY = Math.round(pt.y + anchorItem.height + 5);
                            const aboveY = Math.round(pt.y - tipH - 5);
                            if (belowY + tipH <= panelRoot.height - 6)
                                targetY = belowY;
                            else
                                targetY = Math.max(6, aboveY);
                        }

                        function applyPending() {
                            if (!pendingItem)
                                return;
                            anchorItem = pendingItem;
                            labelText = pendingLabel;
                            badgeText = pendingBadge;
                            updatePosition();
                        }

                        function showFor(item, label, badge, delayMs) {
                            if (!item || !label)
                                return;
                            tipHideTimer.stop();
                            pendingItem = item;
                            pendingLabel = label;
                            pendingBadge = badge || "";
                            if (showing) {
                                tipShowTimer.stop();
                                applyPending();
                            } else {
                                tipShowTimer.interval = delayMs > 0 ? delayMs : 280;
                                tipShowTimer.restart();
                            }
                        }

                        function hideFor(item) {
                            if (!item || pendingItem === item) {
                                tipShowTimer.stop();
                                pendingItem = null;
                            }
                            if (!item || anchorItem === item)
                                tipHideTimer.restart();
                        }

                        function clearNow() {
                            tipShowTimer.stop();
                            tipHideTimer.stop();
                            pendingItem = null;
                            showing = false;
                            tipShowAnim.stop();
                            tipHideAnim.restart();
                        }

                        Timer {
                            id: tipShowTimer
                            repeat: false
                            onTriggered: {
                                if (!galleryTooltip.pendingItem)
                                    return;
                                galleryTooltip.applyPending();
                                galleryTooltip.showing = true;
                                tipHideAnim.stop();
                                galleryTooltip.animOpacity = 0;
                                galleryTooltip.animSlide = 3;
                                tipShowAnim.restart();
                            }
                        }

                        Timer {
                            id: tipHideTimer
                            interval: 60
                            repeat: false
                            onTriggered: {
                                galleryTooltip.showing = false;
                                tipShowAnim.stop();
                                tipHideAnim.restart();
                            }
                        }

                        ParallelAnimation {
                            id: tipShowAnim
                            NumberAnimation {
                                target: galleryTooltip
                                property: "animOpacity"
                                from: 0
                                to: 1
                                duration: 110
                                easing.type: Easing.OutCubic
                            }
                            NumberAnimation {
                                target: galleryTooltip
                                property: "animSlide"
                                from: 3
                                to: 0
                                duration: 120
                                easing.type: Easing.OutCubic
                            }
                        }

                        ParallelAnimation {
                            id: tipHideAnim
                            NumberAnimation {
                                target: galleryTooltip
                                property: "animOpacity"
                                from: galleryTooltip.animOpacity
                                to: 0
                                duration: 85
                                easing.type: Easing.InCubic
                            }
                            NumberAnimation {
                                target: galleryTooltip
                                property: "animSlide"
                                from: galleryTooltip.animSlide
                                to: 3
                                duration: 85
                                easing.type: Easing.InCubic
                            }
                        }

                        Rectangle {
                            id: tipCard
                            x: galleryTooltip.targetX
                            y: galleryTooltip.targetY + galleryTooltip.animSlide
                            implicitWidth: Math.min(panelRoot.width - 12, tipRow.implicitWidth + 14)
                            implicitHeight: tipRow.implicitHeight + 8
                            opacity: galleryTooltip.animOpacity
                            color: theme.bg_dark
                            border.width: 1
                            border.color: theme.accent
                            radius: 0
                            antialiasing: false

                            onImplicitWidthChanged: {
                                if (galleryTooltip.showing)
                                    galleryTooltip.updatePosition();
                            }

                            Rectangle {
                                anchors {
                                    left: parent.left
                                    top: parent.top
                                    bottom: parent.bottom
                                }
                                width: 2
                                color: theme.accent
                            }

                            Row {
                                id: tipRow
                                anchors.centerIn: parent
                                anchors.horizontalCenterOffset: 1
                                spacing: 6

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: galleryTooltip.labelText
                                    textFormat: Text.PlainText
                                    color: theme.fg
                                    font.family: root.fontFamily
                                    font.pixelSize: 9
                                    elide: Text.ElideRight
                                    maximumLineCount: 1
                                }

                                Rectangle {
                                    visible: galleryTooltip.badgeText !== ""
                                    anchors.verticalCenter: parent.verticalCenter
                                    implicitWidth: tipBadgeText.implicitWidth + 6
                                    implicitHeight: tipBadgeText.implicitHeight + 3
                                    color: Qt.alpha(theme.accent, 0.16)
                                    border.width: 1
                                    border.color: Qt.alpha(theme.accent, 0.50)
                                    radius: 0

                                    Text {
                                        id: tipBadgeText
                                        anchors.centerIn: parent
                                        text: galleryTooltip.badgeText
                                        textFormat: Text.PlainText
                                        color: theme.accent
                                        font.family: root.fontFamily
                                        font.pixelSize: 8
                                        font.bold: true
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    Component {
        id: thumbnailCard

        FocusScope {
            id: tile
            required property var record
            property var thumb
            property bool previewRevealed: false
            readonly property bool previewHidden: !previewRevealed && ((record.rating === "sensitive" && !root.showNsfw) || (record.rating !== "safe" && record.rating !== "sensitive" && !root.showUnrated))
            readonly property bool ratingMenuOpen: root.activeRatingKey === record.key
            readonly property bool showingActions: pointer.hovered || activeFocus || ratingMenuOpen
            readonly property bool narrowCard: width < 145
            readonly property bool compactCard: width < 118 || height < 92
            readonly property bool tinyHeight: height < 72
            readonly property int actionBtnSize: compactCard ? 18 : 21
            readonly property int actionGap: compactCard ? 1 : 2
            readonly property bool reviewVisible: root.reviewReady && /^\d+$/.test(record.key)
            readonly property bool copyVisible: !record.in_personal && (!record.in_apos || record.personal_copyable === true)
            readonly property int actionCount: 3 + (reviewVisible ? 1 : 0) + (copyVisible ? 1 : 0)
            readonly property string resolvedSource: {
                if (previewHidden)
                    return "";
                if (thumb)
                    return root.fileUrl(thumb);
                if (thumb === "" && root.canDirectFallback(record.path))
                    return root.fileUrl(record.path);
                return "";
            }
            readonly property bool imageBroken: !previewHidden && (image.status === Image.Error || (thumb === "" && !root.canDirectFallback(record.path)))
            readonly property bool imageLoading: !previewHidden && image.status !== Image.Ready && !imageBroken
            property real reveal: showingActions ? 1 : 0
            clip: true
            activeFocusOnTab: true
            Keys.onEscapePressed: root.dismiss()
            Keys.onReturnPressed: activate()
            Keys.onEnterPressed: activate()

            function animateRemoval() {
                tile.enabled = false;
                tile.z = 1;
                removal.start();
            }

            function animateRating() {
                ratingPulse.restart();
            }

            ParallelAnimation {
                id: removal
                NumberAnimation {
                    target: tile
                    property: "opacity"
                    to: 0
                    duration: 160
                    easing.type: Easing.OutCubic
                }
                NumberAnimation {
                    target: tile
                    property: "scale"
                    to: 0.88
                    duration: 160
                    easing.type: Easing.OutCubic
                }
                onFinished: tile.destroy()
            }

            function activate() {
                root.tipsCleared();
                if (previewHidden)
                    previewRevealed = true;
                else
                    root.openInViewer(record);
            }

            Behavior on reveal {
                NumberAnimation {
                    duration: 145
                    easing.type: Easing.OutCubic
                }
            }

            Rectangle {
                anchors.fill: parent
                color: theme.accent
                opacity: 0
                z: 20
                NumberAnimation on opacity {
                    id: ratingPulse
                    running: false
                    from: 0.26
                    to: 0
                    duration: 320
                    easing.type: Easing.OutCubic
                }
            }

            Rectangle {
                anchors.fill: parent
                color: theme.bg_dark
            }

            HoverHandler {
                id: pointer
                cursorShape: Qt.PointingHandCursor
                onHoveredChanged: {
                    if (hovered && tile.previewHidden) {
                        const kind = tile.record.rating === "sensitive" ? "NSFW preview hidden" : "Unrated preview hidden";
                        root.tipRequested(tile, kind + " · Click to reveal", tile.record.rating === "sensitive" ? "NSFW" : "Unrated", 380);
                    } else if (!hovered) {
                        root.tipDismissed(tile);
                    }
                }
            }

            Column {
                anchors.centerIn: parent
                spacing: tile.compactCard ? 3 : 5
                visible: image.status !== Image.Ready
                width: Math.max(20, tile.width - 12)

                Text {
                    id: stateGlyph
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: tile.previewHidden ? "󰈉" : tile.imageBroken ? "󰋮" : "󰋩"
                    font.family: root.fontFamily
                    font.pixelSize: tile.compactCard ? 16 : 21
                    color: tile.previewHidden ? (tile.record.rating === "sensitive" ? Qt.alpha(theme.accent, 0.85) : Qt.alpha(theme.fg_light, 0.72)) : tile.imageBroken ? Qt.alpha(theme.error, 0.75) : Qt.alpha(theme.fg, 0.55)

                    SequentialAnimation on opacity {
                        running: tile.imageLoading
                        loops: Animation.Infinite
                        NumberAnimation {
                            from: 0.32
                            to: 0.88
                            duration: 550
                            easing.type: Easing.InOutSine
                        }
                        NumberAnimation {
                            from: 0.88
                            to: 0.32
                            duration: 550
                            easing.type: Easing.InOutSine
                        }
                    }
                    Binding on opacity {
                        when: !tile.imageLoading
                        value: 1
                    }
                }

                Rectangle {
                    visible: tile.previewHidden
                    anchors.horizontalCenter: parent.horizontalCenter
                    implicitWidth: Math.min(tile.width - 10, hiddenLabel.implicitWidth + 10)
                    implicitHeight: hiddenLabel.implicitHeight + 4
                    color: Qt.alpha(theme.bg, 0.88)
                    border.width: 1
                    border.color: tile.record.rating === "sensitive" ? Qt.alpha(theme.accent, 0.55) : Qt.alpha(theme.fg_light, 0.28)
                    radius: 0

                    Text {
                        id: hiddenLabel
                        anchors.centerIn: parent
                        width: Math.min(implicitWidth, parent.width - 6)
                        elide: Text.ElideRight
                        horizontalAlignment: Text.AlignHCenter
                        text: tile.narrowCard ? (tile.record.rating === "sensitive" ? "NSFW" : "Unrated") : (tile.record.rating === "sensitive" ? "NSFW · Click" : "Unrated · Click")
                        color: tile.record.rating === "sensitive" ? theme.accent : theme.fg_light
                        font.family: root.fontFamily
                        font.pixelSize: tile.compactCard ? 8 : 9
                    }
                }
            }

            Rectangle {
                visible: tile.imageLoading
                anchors {
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                }
                height: 2
                color: Qt.alpha(theme.accent, 0.16)

                Rectangle {
                    width: parent.width * 0.35
                    height: parent.height
                    color: theme.accent
                    NumberAnimation on x {
                        running: tile.imageLoading
                        from: -tile.width * 0.35
                        to: tile.width
                        loops: Animation.Infinite
                        duration: 850
                        easing.type: Easing.InOutSine
                    }
                }
            }

            Image {
                id: image
                anchors.fill: parent
                source: tile.resolvedSource
                asynchronous: true
                smooth: true
                mipmap: true
                opacity: status === Image.Ready ? 1 : 0
                Behavior on opacity {
                    NumberAnimation {
                        duration: 130
                    }
                }
                sourceSize: Qt.size(420, 420)
                fillMode: Image.PreserveAspectCrop

                TapHandler {
                    onTapped: tile.activate()
                }
            }

            Rectangle {
                anchors.fill: parent
                color: "transparent"
                border.color: Qt.alpha(theme.accent, tile.reveal)
            }

            Rectangle {
                visible: !tile.tinyHeight
                anchors {
                    bottom: parent.bottom
                    left: parent.left
                    right: parent.right
                }
                height: Math.min(tile.compactCard ? 26 : 36, tile.height * 0.42)
                opacity: tile.reveal
                gradient: Gradient {
                    GradientStop {
                        position: 0
                        color: "transparent"
                    }
                    GradientStop {
                        position: 1
                        color: Qt.alpha(theme.bg_dark, 0.94)
                    }
                }
            }

            Text {
                visible: !tile.tinyHeight
                anchors {
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                    margins: tile.compactCard ? 4 : 6
                }
                opacity: tile.reveal
                transform: Translate {
                    y: (1 - tile.reveal) * 5
                }
                textFormat: Text.PlainText
                text: tile.record.title
                color: theme.fg
                font.family: root.fontFamily
                font.pixelSize: tile.compactCard ? 9 : 11
                elide: Text.ElideRight
            }

            Rectangle {
                id: actionBar
                anchors {
                    top: parent.top
                    right: parent.right
                    margins: tile.compactCard ? 3 : 4
                }
                width: actionFlow.width + 4
                height: actionFlow.implicitHeight + 4
                color: Qt.alpha(theme.bg_dark, 0.86)
                border.width: 1
                border.color: Qt.alpha(theme.accent, 0.30)
                radius: 0
                opacity: tile.reveal
                visible: opacity > 0
                enabled: tile.showingActions
                transform: Translate {
                    y: (1 - tile.reveal) * -4
                }

                Flow {
                    id: actionFlow
                    anchors.centerIn: parent
                    readonly property int singleRowWidth: tile.actionCount * tile.actionBtnSize + Math.max(0, tile.actionCount - 1) * tile.actionGap
                    readonly property int maxFlowWidth: Math.max(tile.actionBtnSize, tile.width - (tile.compactCard ? 10 : 12))
                    width: Math.min(singleRowWidth, maxFlowWidth)
                    spacing: tile.actionGap

                    IconButton {
                        glyph: "󰸉"
                        hint: tile.record.rating !== "safe" ? "Set wallpaper requires a safe image" : (tile.record.in_apos || tile.record.copyable) ? "Set as wallpaper" : "Requires a landscape wallpaper"
                        hintBadge: tile.record.rating === "safe" && (tile.record.in_apos || tile.record.copyable) ? "Apply" : ""
                        onImage: true
                        compact: tile.compactCard
                        enabled: tile.record.rating === "safe" && (tile.record.in_apos || tile.record.copyable) && !actionProcess.running
                        onClicked: root.act("set", tile.record)
                    }
                    IconButton {
                        id: reviewButton
                        glyph: tile.record.rating === "safe" ? "󰕥" : tile.record.rating === "sensitive" ? "󰈉" : "󰒘"
                        hint: "Rating: " + (tile.record.rating === "safe" ? "Safe" : tile.record.rating === "sensitive" ? "NSFW" : "Unrated")
                        hintBadge: "Change"
                        onImage: true
                        compact: tile.compactCard
                        marked: tile.record.rating === "sensitive" || tile.ratingMenuOpen
                        visible: tile.reviewVisible
                        enabled: !actionProcess.running
                        onClicked: root.ratingMenuRequested(reviewButton, tile.record)
                    }
                    IconButton {
                        glyph: "󰆏"
                        visible: tile.copyVisible
                        hint: tile.record.personal_copyable ? "Copy to Wallpaper Folder" : "Copy requires a desktop wallpaper"
                        onImage: true
                        compact: tile.compactCard
                        enabled: tile.record.personal_copyable === true && !actionProcess.running
                        onClicked: root.act("copy", tile.record)
                    }
                    IconButton {
                        glyph: tile.record.favorite ? "󰃀" : "󰃃"
                        hint: tile.record.favorite ? "Remove bookmark" : "Bookmark image"
                        onImage: true
                        compact: tile.compactCard
                        marked: tile.record.favorite
                        enabled: !actionProcess.running
                        onClicked: root.act("favorite", tile.record)
                    }
                    IconButton {
                        glyph: "󰆴"
                        hint: "Move to Trash"
                        onImage: true
                        compact: tile.compactCard
                        enabled: !actionProcess.running
                        onClicked: {
                            root.tipsCleared();
                            root.selectedForTrash = tile.record;
                        }
                    }
                }
            }

            Rectangle {
                id: aposBadge
                visible: tile.record.in_apos === true && !(tile.showingActions && tile.width < 195)
                anchors {
                    top: parent.top
                    left: parent.left
                    margins: tile.compactCard ? 3 : 5
                }
                implicitWidth: aposBadgeText.implicitWidth + (tile.narrowCard ? 6 : 8)
                implicitHeight: aposBadgeText.implicitHeight + 3
                color: Qt.alpha(theme.bg_dark, 0.82)
                border.width: 1
                border.color: Qt.alpha(theme.accent, 0.35)
                radius: 0

                Text {
                    id: aposBadgeText
                    anchors.centerIn: parent
                    text: tile.narrowCard ? "󰄬" : "󰄬 Apostrophe"
                    color: theme.fg
                    font.family: root.fontFamily
                    font.pixelSize: tile.compactCard ? 8 : 9
                    Accessible.name: "Already in Apostrophe"
                }

                HoverHandler {
                    id: badgePointer
                    onHoveredChanged: {
                        if (hovered)
                            root.tipRequested(aposBadge, "Already in Apostrophe library", "", 320);
                        else
                            root.tipDismissed(aposBadge);
                    }
                }
            }

            Text {
                visible: tile.record.favorite && !tile.showingActions
                anchors {
                    top: parent.top
                    right: parent.right
                    margins: tile.compactCard ? 4 : 5
                }
                text: "󰃀"
                color: theme.accent
                style: Text.Outline
                styleColor: theme.bg_dark
                font.family: root.fontFamily
                font.pixelSize: tile.compactCard ? 12 : 15
            }
        }
    }

    component GalleryMenu: Controls.Menu {
        popupType: Controls.Popup.Item
        padding: 2
        onClosed: root.tipsCleared()
        background: Rectangle {
            color: theme.bg_dark
            border.width: 1
            border.color: theme.accent
            radius: 0
        }
    }

    component ActionItem: Controls.MenuItem {
        id: entry
        property string glyph: ""
        property string hint: ""
        property string hintBadge: ""
        implicitHeight: 21
        padding: 5
        hoverEnabled: true
        onHoveredChanged: {
            if (hovered && hint.length > 0)
                root.tipRequested(entry, hint, hintBadge, 360);
            else
                root.tipDismissed(entry);
        }
        contentItem: RowLayout {
            spacing: 6
            Text {
                color: entry.enabled ? theme.accent : Qt.alpha(theme.fg, 0.42)
                text: entry.glyph
                font.family: root.fontFamily
                font.pixelSize: 11
            }
            Text {
                Layout.fillWidth: true
                text: entry.text
                textFormat: Text.PlainText
                color: entry.enabled ? theme.fg : Qt.alpha(theme.fg, 0.42)
                font.family: root.fontFamily
                font.pixelSize: 10
                elide: Text.ElideRight
            }
            Text {
                visible: entry.checkable || entry.subMenu !== null
                color: theme.accent
                text: entry.checkable ? entry.checked ? "󰄬" : "" : "󰅂"
                font.family: root.fontFamily
                font.pixelSize: 11
            }
        }
        indicator: null
        arrow: null
        background: Rectangle {
            color: entry.highlighted ? theme.bg_light : "transparent"
        }
    }

    component IconButton: Controls.Button {
        id: iconControl
        required property string glyph
        required property string hint
        property string hintBadge: ""
        property bool marked: false
        property bool onImage: false
        property bool compact: false
        implicitWidth: compact ? 18 : 21
        implicitHeight: compact ? 18 : 21
        padding: 0
        hoverEnabled: true
        Accessible.name: hint

        HoverHandler {
            id: iconPointer
            onHoveredChanged: {
                if (hovered && iconControl.hint.length > 0)
                    root.tipRequested(iconControl, iconControl.hint, iconControl.hintBadge, 260);
                else
                    root.tipDismissed(iconControl);
            }
        }

        contentItem: Text {
            text: iconControl.glyph
            style: Text.Normal
            color: !iconControl.enabled ? Qt.alpha(theme.fg, 0.36) : iconControl.marked || iconPointer.hovered ? theme.accent : theme.fg
            font.family: root.fontFamily
            font.pixelSize: iconControl.compact ? 10 : 12
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            color: (iconControl.enabled && (iconPointer.hovered || iconControl.activeFocus)) ? (iconControl.onImage ? Qt.alpha(theme.accent, 0.16) : theme.bg_light) : "transparent"
        }
    }

    component GalleryButton: Controls.Button {
        id: control
        property bool marked: false
        property bool danger: false
        property string hint: ""
        property string hintBadge: ""
        property string glyph: ""
        implicitHeight: 25
        implicitWidth: Math.max(24, label.implicitWidth + 10)
        horizontalPadding: 5
        verticalPadding: 0
        hoverEnabled: true
        Accessible.name: hint || text

        onHoveredChanged: {
            if (hovered && hint.length > 0)
                root.tipRequested(control, hint, hintBadge, 280);
            else
                root.tipDismissed(control);
        }

        contentItem: Text {
            id: label
            textFormat: Text.PlainText
            text: control.glyph ? control.glyph + " " + control.text : control.text
            color: !control.enabled ? Qt.alpha(theme.fg, 0.40) : control.danger ? theme.error : control.marked ? theme.accent : theme.fg
            font.family: root.fontFamily
            font.pixelSize: 11
            elide: Text.ElideRight
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }

        background: Rectangle {
            color: control.danger ? Qt.alpha(theme.error, control.hovered ? 0.22 : 0.12) : (control.hovered || control.marked ? theme.bg_light : theme.bg_dark)
            border.color: control.danger ? theme.error : (control.marked || control.activeFocus ? theme.accent : Qt.alpha(theme.fg, 0.16))
        }
    }
}
