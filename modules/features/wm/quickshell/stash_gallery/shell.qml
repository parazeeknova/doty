import QtQuick
import QtQuick.Controls.Basic as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root
    readonly property string executable: Quickshell.env("DOTY_STASH_COMMAND") || decodeURIComponent(Qt.resolvedUrl("gallery_backend").toString().replace(/^file:\/\//, ""))
    readonly property string fontFamily: "FiraCode Nerd Font"
    property string screenName: Quickshell.env("QS_STASH_SCREEN")
    property string query: ""
    property string album: ""
    property bool sensitive: false
    property bool onlyFavorites: false
    property bool semantic: false
    property var albums: []
    property var history: []
    property var pending: null
    property var request: null
    property int revision: 0
    property int loaded: 0
    property bool more: false
    property string message: ""
    property bool messageError: false
    property var board: null
    property var selectedForTrash: null
    property var missing: ({})
    signal closeRequested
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
            root.reload(false);
        }
    }

    Component.onCompleted: {
        if (!screenName)
            screenName = Hyprland.focusedMonitor?.name || Quickshell.screens[0]?.name || "";
        reload(false);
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

    function showMessage(text, error) {
        message = text || "";
        messageError = error;
    }

    function reload(remember) {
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

    function loadMore() {
        if (more && !listProcess.running && !pending && loaded > 0) {
            pending = {
                offset: loaded,
                remember: false,
                revision: revision
            };
            startList();
        }
    }

    function startList() {
        if (listProcess.running || !pending)
            return;
        request = pending;
        pending = null;
        const args = {
            query: query,
            album: album,
            favorites: onlyFavorites,
            sensitive: sensitive,
            semantic: semantic,
            offset: request.offset,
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
                albums = page.albums;
                history = page.history;
                showMessage(page.status || "", false);
                if (board)
                    board.replace(page.items);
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
            } else if (root.runningAction === "copy") {
                root.showMessage("Copied to Doty", false);
            } else if (root.runningAction === "favorite" && root.board && !root.onlyFavorites) {
                root.board.setFavorite(root.actionRecord.favorite_key, !root.actionRecord.favorite);
            } else if (root.runningAction === "trash" && root.board && !listProcess.running) {
                root.loaded = Math.max(0, root.loaded - 1);
                root.board.remove(root.actionRecord.key);
                root.showMessage("Moved to Trash", false);
            } else {
                root.reload(false);
            }
        }
    }

    Variants {
        model: {
            const screen = Quickshell.screens.find(entry => entry.name === root.screenName);
            return screen ? [screen] : Quickshell.screens.slice(0, 1);
        }

        delegate: PanelWindow {
            id: panel
            required property var modelData
            readonly property bool horizontal: theme.floatingMode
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
                enter.stop();
                leave.start();
            }

            screen: modelData
            anchors {
                top: true
                left: true
                right: panel.horizontal
                bottom: !panel.horizontal
            }
            margins {
                top: panel.horizontal ? 19 : 2
                left: panel.horizontal ? 2 : 23
                right: panel.horizontal ? 2 : 0
                bottom: panel.horizontal ? 0 : 2
            }
            implicitWidth: Math.round(modelData.width * 0.25)
            implicitHeight: Math.round(modelData.height * 0.30)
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
                attachedScreen = modelData.name;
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

            Item {
                id: viewport
                anchors.fill: parent
                clip: true

                Rectangle {
                    anchors.fill: parent
                    color: theme.popupBgColor
                    enabled: !panel.closing
                    opacity: 1 - panel.slide * 0.45
                    transform: Translate {
                        x: panel.horizontal ? 0 : -panel.slide * viewport.width
                        y: panel.horizontal ? -panel.slide * viewport.height : 0
                    }
                    Keys.onEscapePressed: root.dismiss()
                    border.color: Qt.alpha(theme.accent, 0.26)

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 8
                        spacing: 5

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 4

                            Controls.TextField {
                                id: search
                                Layout.fillWidth: true
                                Layout.preferredHeight: 27
                                focus: true
                                selectByMouse: true
                                placeholderText: "Search Stash"
                                placeholderTextColor: Qt.alpha(theme.fg, 0.58)
                                color: theme.fg
                                selectionColor: theme.accent
                                selectedTextColor: theme.bg
                                font.family: root.fontFamily
                                font.pixelSize: 12
                                leftPadding: 7
                                rightPadding: 7
                                maximumLength: 240
                                background: Rectangle {
                                    color: theme.bg_dark
                                    border.color: search.activeFocus ? theme.accent : Qt.alpha(theme.fg, 0.15)
                                }
                                Keys.onEscapePressed: root.dismiss()
                                onTextEdited: {
                                    root.query = text;
                                    root.semantic = false;
                                    root.revision++;
                                    if (root.pending)
                                        root.pending = null;
                                    searchDelay.restart();
                                }
                                onAccepted: root.submit(text)
                                Controls.ToolTip.visible: hovered
                                Controls.ToolTip.delay: 650
                                Controls.ToolTip.text: "Enter to search by description"
                                Component.onCompleted: forceActiveFocus()
                            }

                            GalleryButton {
                                text: "󰋚"
                                hint: "Recent searches"
                                enabled: root.history.length > 0
                                onClicked: historyMenu.visible = !historyMenu.visible
                            }

                            GalleryButton {
                                text: "󰓎"
                                hint: "Favorites"
                                marked: root.onlyFavorites
                                onClicked: {
                                    root.onlyFavorites = !root.onlyFavorites;
                                    root.album = "";
                                    root.reload(false);
                                }
                            }

                            GalleryButton {
                                text: "󰈲"
                                hint: root.sensitive ? "Hide NSFW and unrated images" : "Show NSFW and unrated images"
                                marked: root.sensitive
                                onClicked: {
                                    root.sensitive = !root.sensitive;
                                    root.album = "";
                                    if (!root.sensitive)
                                        masonry.replace([]);
                                    root.reload(false);
                                }
                            }

                            GalleryButton {
                                text: "󰅖"
                                hint: "Close"
                                onClicked: root.closeRequested()
                            }
                        }

                        ListView {
                            id: historyMenu
                            Layout.fillWidth: true
                            Layout.preferredHeight: Math.min(count, 4) * 27
                            visible: false
                            clip: true
                            model: root.history
                            delegate: GalleryButton {
                                required property string modelData
                                width: historyMenu.width
                                height: 27
                                text: modelData
                                onClicked: {
                                    search.text = modelData;
                                    historyMenu.visible = false;
                                    search.forceActiveFocus();
                                    root.submit(modelData);
                                }
                            }
                        }

                        ListView {
                            id: chips
                            Layout.fillWidth: true
                            Layout.preferredHeight: 22
                            Layout.minimumWidth: 0
                            orientation: ListView.Horizontal
                            boundsBehavior: Flickable.StopAtBounds
                            clip: true
                            spacing: 4
                            model: [["", 0]].concat(root.albums)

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

                            delegate: GalleryButton {
                                required property var modelData
                                readonly property string key: modelData[0]
                                width: implicitWidth
                                height: chips.height
                                marked: root.album === key
                                text: key ? key.split("/").pop().replace(/-/g, " ") : "All"
                                hint: key ? key.replace("/", " · ") + " · " + modelData[1] : "All albums"
                                onClicked: {
                                    root.album = key;
                                    root.reload(false);
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 1
                            color: Qt.alpha(theme.accent, 0.18)
                        }

                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true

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

                            Text {
                                anchors.centerIn: parent
                                visible: masonry.records.length === 0
                                text: listProcess.running ? "Loading…" : (root.messageError ? "Stash unavailable" : "No matching images")
                                font.family: root.fontFamily
                                font.pixelSize: 13
                                color: theme.fg_light
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: text.length > 0
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            text: root.message || (listProcess.running && root.semantic ? "Searching images…" : "")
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

        Rectangle {
            id: tile
            required property var record
            property var thumb
            readonly property bool showingActions: pointer.hovered || activeFocus || menuButton.activeFocus || actionMenu.visible
            color: theme.bg_dark
            clip: true
            activeFocusOnTab: true
            Keys.onEscapePressed: root.dismiss()

            HoverHandler {
                id: pointer
            }

            Text {
                anchors.centerIn: parent
                text: "󰋩"
                font.family: root.fontFamily
                font.pixelSize: 20
                color: Qt.alpha(theme.fg, 0.45)
                visible: image.status !== Image.Ready
            }

            Image {
                id: image
                anchors.fill: parent
                source: root.fileUrl(tile.thumb)
                asynchronous: true
                sourceSize: Qt.size(360, 360)
                fillMode: Image.PreserveAspectCrop
            }

            Rectangle {
                anchors.fill: parent
                color: "transparent"
                border.color: tile.showingActions ? theme.accent : Qt.alpha(theme.fg, 0.10)
            }

            Text {
                id: caption
                anchors {
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                    margins: 5
                }
                visible: tile.showingActions
                padding: 4
                textFormat: Text.PlainText
                text: tile.record.title
                color: theme.fg
                style: Text.Outline
                styleColor: theme.bg_dark
                font.family: root.fontFamily
                font.pixelSize: 11
                elide: Text.ElideRight
            }

            GalleryButton {
                id: menuButton
                anchors {
                    top: parent.top
                    right: parent.right
                    margins: 4
                }
                visible: tile.showingActions
                text: "󰇙"
                hint: "Image actions"
                onClicked: actionMenu.open()
            }

            Controls.Menu {
                id: actionMenu
                parent: menuButton
                popupType: Controls.Popup.Item
                x: menuButton.width - width
                y: menuButton.height + 3
                width: 148
                padding: 3
                background: Rectangle {
                    color: theme.bg_dark
                    border.color: theme.accent
                }
                ActionItem {
                    text: "Copy to Doty"
                    enabled: tile.record.copyable && !actionProcess.running
                    onTriggered: root.act("copy", tile.record)
                }
                ActionItem {
                    text: tile.record.favorite ? "Unfavorite" : "Favorite"
                    enabled: !actionProcess.running
                    onTriggered: root.act("favorite", tile.record)
                }
                ActionItem {
                    text: "Move to Trash"
                    enabled: !actionProcess.running
                    onTriggered: root.selectedForTrash = tile.record
                }
            }

            Text {
                visible: tile.record.favorite && !tile.showingActions
                anchors {
                    top: parent.top
                    right: parent.right
                    margins: 5
                }
                text: "󰓎"
                color: theme.accent
                style: Text.Outline
                styleColor: theme.bg_dark
                font.family: root.fontFamily
                font.pixelSize: 15
            }
        }
    }

    component ActionItem: Controls.MenuItem {
        id: entry
        implicitHeight: 24
        contentItem: Text {
            text: entry.text
            color: entry.enabled ? theme.fg : Qt.alpha(theme.fg, 0.42)
            font.family: root.fontFamily
            font.pixelSize: 11
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            color: entry.highlighted ? theme.bg_light : "transparent"
        }
    }

    component GalleryButton: Controls.Button {
        id: control
        property bool marked: false
        property string hint: ""
        implicitHeight: 25
        implicitWidth: Math.max(24, label.implicitWidth + 10)
        horizontalPadding: 5
        verticalPadding: 0
        hoverEnabled: true
        Accessible.name: hint || text

        contentItem: Text {
            id: label
            textFormat: Text.PlainText
            text: control.text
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
