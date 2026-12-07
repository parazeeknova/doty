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
    signal closeRequested
    signal resultsChanged
    property string runningAction: ""
    property var actionRecord: null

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

    function openInViewer(record) {
        if (record.path) {
            Quickshell.execDetached(["/run/current-system/sw/bin/apos", "view", "image", record.path, String(record.width || 0), String(record.height || 0), galleryScreen?.name ?? ""]);
            closeRequested();
        }
    }

    function showMessage(text, error) {
        message = text || "";
        messageError = error;
    }

    function reload(remember) {
        if (!preferencesReady)
            return;
        savePreferences();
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
        if (more && !listProcess.running && !pending && !refreshPending && loaded > 0) {
            pending = {
                offset: loaded,
                remember: false,
                revision: revision
            };
            startList();
        }
    }

    function startList() {
        if (!preferencesReady || listProcess.running || searchDelay.running)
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
                if (page.status || messageError)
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
        // Drop requests belonging to cards the user has already scrolled past.
        const batch = Object.keys(missing).filter(key => board.active[key]).sort((left, right) => board.distanceToViewportStart(left) - board.distanceToViewportStart(right)).slice(0, 6);
        missing = ({});
        if (batch.length === 0)
            return;
        thumbProcess.command = [executable, "gallery", "thumbs"].concat(batch);
        thumbProcess.running = true;
    }

    function act(action, record) {
        if (actionProcess.running)
            return;
        runningAction = action;
        actionRecord = record;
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
                    root.board.acceptThumb(thumb.key, thumb.path);
                } catch (error) {}
            }
        }
        onExited: (code, status) => {
            // Refill from the live viewport instead of accumulating requests
            // for images that are no longer visible.
            if (root.board)
                for (const key of Object.keys(root.board.active))
                    if (root.board.active[key].thumb == null)
                        root.missing[key] = true;
            if (code === 0)
                thumbDelay.restart();
        }
    }

    Process {
        id: actionProcess
        stdout: StdioCollector {}
        stderr: StdioCollector {
            id: actionErr
        }
        onExited: (code, status) => {
            if (code !== 0) {
                root.showMessage(actionErr.text.trim() || "Stash action failed", true);
            } else if (root.runningAction === "set" || root.runningAction === "copy") {
                root.showMessage(root.runningAction === "set" ? "Wallpaper set" : "Copied to Apostrophe", false);
                root.refreshAssets();
            } else if (root.runningAction === "favorite" && root.board && !root.onlyFavorites) {
                root.board.setFavorite(root.actionRecord.favorite_key, !root.actionRecord.favorite);
                root.refreshAssets();
            } else if (root.runningAction === "trash") {
                root.showMessage("Moved to Trash", false);
                root.refreshAssets();
            } else if (root.runningAction === "mark-safe" || root.runningAction === "mark-nsfw") {
                root.showMessage(root.runningAction === "mark-safe" ? "Marked safe" : "Marked NSFW", false);
                if (root.board)
                    root.board.replace([]);
                root.reload(false);
            } else {
                root.refreshAssets();
            }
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
                                Controls.ToolTip.visible: hovered
                                Controls.ToolTip.delay: 650
                                Controls.ToolTip.text: "Enter to search by description"
                                Component.onCompleted: if (enabled)
                                    forceActiveFocus()
                            }

                            IconButton {
                                id: headerButton
                                glyph: "󰇙"
                                hint: "Gallery options"
                                marked: root.showNsfw || root.showUnrated || root.onlyFavorites || root.onlyAvatars || headerMenu.visible
                                onClicked: headerMenu.open()
                            }

                            GalleryMenu {
                                id: headerMenu
                                parent: headerButton
                                x: headerButton.width - width
                                y: headerButton.height + 2
                                width: 220
                                delegate: ActionItem {
                                    glyph: "󰋚"
                                }

                                ActionItem {
                                    glyph: "󰈲"
                                    text: "Show NSFW"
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
                                    glyph: "󰋽"
                                    text: "Show unrated previews (may be NSFW)"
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
                                        chips.contentX = Math.max(0, Math.min(chips.contentWidth - chips.width, chips.contentX - delta * 0.65));
                                        event.accepted = true;
                                    }
                                }
                            }

                            delegate: Controls.Button {
                                id: chip
                                required property var modelData
                                readonly property string key: modelData[0]
                                readonly property bool selected: root.album === key
                                width: label.implicitWidth + 6
                                height: chips.height
                                topPadding: 0
                                bottomPadding: 1
                                horizontalPadding: 3
                                hoverEnabled: true
                                text: key ? "󰉋 " + key.split("/").pop().replace(/-/g, " ") : "󰋩 All"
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
                                onClicked: {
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
                                onWheel: event => event.accepted = masonry.scrollWheel(event)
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
                                    text: root.searching ? "󰍉" : root.messageError ? "󰀪" : "󰋨"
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

                    Rectangle {
                        visible: root.selectedForTrash !== null
                        anchors.fill: parent
                        color: Qt.alpha(theme.bg_dark, 0.82)
                        z: 2
                        MouseArea {
                            anchors.fill: parent
                        }

                        Rectangle {
                            anchors.centerIn: parent
                            width: Math.min(320, parent.width - 24)
                            height: 110
                            color: theme.bg
                            border.color: theme.accent

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 12
                                Text {
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    text: root.selectedForTrash ? root.selectedForTrash.title : ""
                                    color: theme.fg
                                    font.family: root.fontFamily
                                    font.pixelSize: 13
                                }
                                Text {
                                    text: "Move this image to Trash?"
                                    color: theme.fg
                                    font.family: root.fontFamily
                                }
                                RowLayout {
                                    Layout.alignment: Qt.AlignRight
                                    GalleryButton {
                                        text: "Cancel"
                                        onClicked: root.selectedForTrash = null
                                    }
                                    GalleryButton {
                                        text: "Move to Trash"
                                        glyph: "󰆴"
                                        marked: true
                                        onClicked: {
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
        }
    }

    Component {
        id: thumbnailCard

        FocusScope {
            id: tile
            required property var record
            property var thumb
            property bool previewRevealed: false
            readonly property bool previewHidden: !previewRevealed && (record.rating === "sensitive" || (record.rating !== "safe" && !root.showUnrated))
            readonly property bool showingActions: pointer.hovered || activeFocus
            property real reveal: showingActions ? 1 : 0
            clip: true
            activeFocusOnTab: true
            Keys.onEscapePressed: root.dismiss()
            Keys.onReturnPressed: activate()
            Keys.onEnterPressed: activate()

            function activate() {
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
                color: theme.bg_dark
            }

            HoverHandler {
                id: pointer
                cursorShape: Qt.PointingHandCursor
            }

            Text {
                anchors.centerIn: parent
                text: tile.previewHidden ? "󰈲" : image.status === Image.Error || tile.thumb === "" ? "󰋨" : "󰋩"
                font.family: root.fontFamily
                font.pixelSize: 20
                color: Qt.alpha(theme.fg, 0.45)
                visible: image.status !== Image.Ready
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 5
                visible: tile.previewHidden && !tile.showingActions
                text: tile.record.rating === "sensitive" ? "NSFW" : "Unrated"
                color: theme.fg_light
                font.family: root.fontFamily
                font.pixelSize: 9
            }

            Image {
                id: image
                anchors.fill: parent
                source: tile.previewHidden ? "" : root.fileUrl(tile.thumb)
                asynchronous: true
                opacity: status === Image.Ready ? 1 : 0
                Behavior on opacity {
                    NumberAnimation {
                        duration: 130
                    }
                }
                sourceSize: Qt.size(360, 360)
                fillMode: Image.PreserveAspectFit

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
                anchors {
                    bottom: parent.bottom
                    left: parent.left
                    right: parent.right
                }
                height: Math.min(38, tile.height * 0.48)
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
                anchors {
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                    margins: 6
                }
                opacity: tile.reveal
                transform: Translate {
                    y: (1 - tile.reveal) * 5
                }
                textFormat: Text.PlainText
                text: tile.record.title
                color: theme.fg
                font.family: root.fontFamily
                font.pixelSize: 11
                elide: Text.ElideRight
            }

            Row {
                anchors {
                    top: parent.top
                    right: parent.right
                    margins: 4
                }
                spacing: 2
                opacity: tile.reveal
                visible: opacity > 0
                enabled: tile.showingActions
                transform: Translate {
                    y: (1 - tile.reveal) * -4
                }

                IconButton {
                    glyph: "󰸉"
                    hint: "Set wallpaper"
                    onImage: true
                    enabled: tile.record.rating === "safe" && (tile.record.in_apos || tile.record.copyable) && !actionProcess.running
                    onClicked: root.act("set", tile.record)
                }
                IconButton {
                    id: reviewButton
                    glyph: "󰒡"
                    hint: "Review content rating"
                    onImage: true
                    visible: root.reviewReady && /^\d+$/.test(tile.record.key)
                    enabled: !actionProcess.running
                    onClicked: ratingMenu.open()

                    GalleryMenu {
                        id: ratingMenu
                        parent: reviewButton
                        y: reviewButton.height
                        ActionItem {
                            glyph: "󰄬"
                            text: "Mark safe"
                            enabled: tile.record.rating !== "safe"
                            onTriggered: root.act("mark-safe", tile.record)
                        }
                        ActionItem {
                            glyph: "󰈲"
                            text: "Mark NSFW"
                            enabled: tile.record.rating !== "sensitive"
                            onTriggered: root.act("mark-nsfw", tile.record)
                        }
                    }
                }
                IconButton {
                    glyph: "󰆏"
                    visible: !tile.record.in_apos
                    hint: tile.record.copyable ? "Copy to Apostrophe" : "Copy requires a safe desktop wallpaper"
                    onImage: true
                    enabled: tile.record.copyable && !actionProcess.running
                    onClicked: root.act("copy", tile.record)
                }
                IconButton {
                    glyph: tile.record.favorite ? "󰃀" : "󰃃"
                    hint: tile.record.favorite ? "Remove bookmark" : "Bookmark image"
                    onImage: true
                    marked: tile.record.favorite
                    enabled: !actionProcess.running
                    onClicked: root.act("favorite", tile.record)
                }
                IconButton {
                    glyph: "󰆴"
                    hint: "Move to Trash"
                    onImage: true
                    enabled: !actionProcess.running
                    onClicked: root.selectedForTrash = tile.record
                }
            }

            Text {
                id: aposBadge
                visible: tile.record.in_apos === true
                anchors {
                    top: parent.top
                    left: parent.left
                    margins: 5
                }
                text: "󰄬 Apostrophe"
                color: theme.fg
                style: Text.Outline
                styleColor: theme.bg_dark
                font.family: root.fontFamily
                font.pixelSize: 10
                Accessible.name: "Already in Apostrophe"

                HoverHandler {
                    id: badgePointer
                }
                Controls.ToolTip.visible: badgePointer.hovered
                Controls.ToolTip.delay: 450
                Controls.ToolTip.text: "Already in Apostrophe"
            }

            Text {
                visible: tile.record.favorite && !tile.showingActions
                anchors {
                    top: parent.top
                    right: parent.right
                    margins: 5
                }
                text: "󰃀"
                color: theme.accent
                style: Text.Outline
                styleColor: theme.bg_dark
                font.family: root.fontFamily
                font.pixelSize: 15
            }
        }
    }

    component GalleryMenu: Controls.Menu {
        popupType: Controls.Popup.Item
        padding: 2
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
        implicitHeight: 21
        padding: 5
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
        property bool marked: false
        property bool onImage: false
        implicitWidth: 21
        implicitHeight: 21
        padding: 0
        hoverEnabled: true
        Accessible.name: hint

        contentItem: Text {
            text: iconControl.glyph
            style: iconControl.onImage ? Text.Outline : Text.Normal
            styleColor: theme.bg_dark
            color: !iconControl.enabled ? Qt.alpha(theme.fg, 0.40) : iconControl.marked || iconControl.hovered ? theme.accent : theme.fg
            font.family: root.fontFamily
            font.pixelSize: 12
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            color: !iconControl.onImage && (iconControl.hovered || iconControl.activeFocus) ? theme.bg_light : "transparent"
        }

        Controls.ToolTip.visible: hovered
        Controls.ToolTip.delay: 450
        Controls.ToolTip.text: hint
    }

    component GalleryButton: Controls.Button {
        id: control
        property bool marked: false
        property string hint: ""
        property string glyph: ""
        implicitHeight: 25
        implicitWidth: Math.max(24, label.implicitWidth + 10)
        horizontalPadding: 5
        verticalPadding: 0
        hoverEnabled: true
        Accessible.name: hint || text

        contentItem: Text {
            id: label
            textFormat: Text.PlainText
            text: control.glyph ? control.glyph + " " + control.text : control.text
            color: !control.enabled ? Qt.alpha(theme.fg, 0.40) : control.marked ? theme.accent : theme.fg
            font.family: root.fontFamily
            font.pixelSize: 11
            elide: Text.ElideRight
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }

        background: Rectangle {
            color: control.hovered || control.marked ? theme.bg_light : theme.bg_dark
            border.color: control.marked || control.activeFocus ? theme.accent : Qt.alpha(theme.fg, 0.16)
        }

        Controls.ToolTip.visible: hovered && hint.length > 0
        Controls.ToolTip.delay: 450
        Controls.ToolTip.text: hint
    }
}
