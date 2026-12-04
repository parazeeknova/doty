pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    property var rawEntries: []
    property var filteredEntries: []
    property string searchQuery: ""
    property int selectedIndex: 0
    property int activeWindow: 0 // 0 = main popup, 1 = preview pane
    property string currentPreviewText: ""
    property string previewDirectory: ""
    property bool preserveNextSelection: false

    readonly property string selectedEntry: (filteredEntries && selectedIndex >= 0 && selectedIndex < filteredEntries.length) ? filteredEntries[selectedIndex] : ""
    readonly property string fontName: "FiraCode Nerd Font"

    signal requestClose

    function imagePreview(id) {
        if (!previewDirectory || !/^\d+$/.test(id))
            return "";
        return "file://" + previewDirectory + "/" + id + ".png";
    }

    function copyEntry(entry, location = false) {
        if (!entry)
            return;
        copyProc.entryText = entry;
        copyProc.copyLocation = location;
        copyProc.running = true;
    }

    function openEntry() {
        if (!selectedEntry)
            return;
        openProc.entryText = selectedEntry;
        openProc.running = true;
    }

    function deleteEntry(entry) {
        if (!entry)
            return;
        root.preserveNextSelection = true;
        deleteProc.entryText = entry;
        deleteProc.running = true;
    }

    function refreshClipboard() {
        root.previewDirectory = "";
        cliphistListProc.running = true;
        decodeScript.running = true;
    }

    function getPreviewType(entry) {
        if (!entry)
            return "text";
        if (entry.indexOf("[[ binary data") !== -1)
            return "image";
        return "text";
    }

    function getEntryId(entry) {
        if (!entry)
            return "";
        return entry.split("\t")[0];
    }

    function getEntryText(entry) {
        if (!entry)
            return "";
        var parts = entry.split("\t");
        if (parts.length > 1)
            return parts.slice(1).join("\t").trim();
        return entry;
    }

    function isFile(text) {
        if (!text)
            return false;
        var trimmed = text.trim();
        return trimmed.startsWith("/") || trimmed.startsWith("file://");
    }

    function isUrl(text) {
        if (!text)
            return false;
        return /^https?:\/\/\S+$/i.test(text.trim());
    }

    function entryKindIcon(entry) {
        if (getPreviewType(entry) === "image")
            return "󰋩";
        var txt = getEntryText(entry);
        if (isFile(txt))
            return "󰈔";
        if (isUrl(txt))
            return "󰖟";
        return "󰅍";
    }

    function hasPreview(entry) {
        if (!entry)
            return false;
        var text = getEntryText(entry);
        if (getPreviewType(entry) === "image")
            return true;
        if (isFile(text))
            return true;
        if (text.length > 80)
            return true;
        return false;
    }

    function cleanFilePath(text) {
        var trimmed = text.trim();
        if (trimmed.startsWith("file://"))
            return trimmed.substring(7);
        return trimmed;
    }

    function getLineCount(text) {
        if (!text)
            return 0;
        return text.split("\n").length;
    }

    function getWordCount(text) {
        if (!text)
            return 0;
        return text.split(/\s+/).filter(Boolean).length;
    }

    function filterEntries(preserveSelection) {
        var prev = selectedIndex;
        if (searchQuery.trim() === "") {
            filteredEntries = rawEntries;
        } else {
            var temp = [];
            var query = searchQuery.toLowerCase();
            for (var i = 0; i < rawEntries.length; i++) {
                var txt = getEntryText(rawEntries[i]).toLowerCase();
                if (txt.indexOf(query) !== -1)
                    temp.push(rawEntries[i]);
            }
            filteredEntries = temp;
        }
        if (preserveSelection && filteredEntries.length > 0)
            selectedIndex = Math.max(0, Math.min(prev, filteredEntries.length - 1));
        else
            selectedIndex = 0;
    }

    function updatePreviewText() {
        decodeTextProc.running = false;
        if (root.selectedEntry) {
            var type = root.getPreviewType(root.selectedEntry);
            if (type === "text" && root.hasPreview(root.selectedEntry)) {
                decodeTextProc.entryText = root.selectedEntry;
                decodeTextProc.running = true;
            } else {
                root.currentPreviewText = root.getEntryText(root.selectedEntry);
            }
        } else {
            root.currentPreviewText = "";
        }
    }

    onSelectedIndexChanged: updatePreviewText()
    onFilteredEntriesChanged: updatePreviewText()
    Component.onCompleted: refreshClipboard()

    Theme {
        id: theme
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        target: "clipboard_popup"
    }

    Process {
        id: decodeScript

        command: ["wabi-desktop", "clipboard", "previews"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: root.previewDirectory = this.text.trim()
        }
    }

    Process {
        id: cliphistListProc

        command: ["wabi-desktop", "clipboard", "list"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                var lines = this.text.split("\n");
                var temp = [];
                for (var i = 0; i < lines.length; i++) {
                    var line = lines[i].trim();
                    if (line !== "")
                        temp.push(line);
                }
                var preserve = root.preserveNextSelection;
                root.preserveNextSelection = false;
                root.rawEntries = temp;
                root.filterEntries(preserve);
            }
        }
    }

    Process {
        id: copyProc

        property string entryText: ""
        property bool copyLocation: false

        command: ["/run/current-system/sw/bin/wabi-desktop", "clipboard", copyLocation ? "copy-location" : "copy", entryText]
        running: false
        onExited: function (code) {
            if (code === 0)
                root.requestClose();
        }
    }

    Process {
        id: openProc

        property string entryText: ""

        command: ["wabi-desktop", "clipboard", "open", entryText]
        running: false
        onExited: function (code) {
            if (code === 0)
                root.requestClose();
        }
    }

    Process {
        id: deleteProc

        property string entryText: ""

        command: ["wabi-desktop", "clipboard", "delete", entryText]
        running: false
        onExited: root.refreshClipboard()
    }

    Process {
        id: wipeProc

        command: ["wabi-desktop", "clipboard", "wipe"]
        running: false
        onExited: root.refreshClipboard()
    }

    Process {
        id: decodeTextProc

        property string entryText: ""

        command: ["wabi-desktop", "clipboard", "decode", entryText]
        running: false

        stdout: StdioCollector {
            onStreamFinished: root.currentPreviewText = this.text
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int mainWidth: 200
                readonly property int previewWidth: 320
                readonly property int paneGap: 8
                readonly property int cardWidth: showPreview ? (mainWidth + paneGap + previewWidth) : mainWidth
                readonly property int cardHeight: Math.min(310, modelData.height - (theme.floatingMode ? 48 : 64))
                property real animSlideX: -cardWidth
                property real animSlideY: -cardHeight
                property real animProgress: 0
                property real animOpacity: 0
                readonly property bool showPreview: root.selectedEntry !== "" ? root.hasPreview(root.selectedEntry) : false

                function closePopup() {
                    if (isClosing)
                        return;

                    isClosing = true;
                    introAnim.stop();
                    exitAnim.start();
                }

                function handleUp() {
                    if (root.activeWindow === 1) {
                        previewScrollView.ScrollBar.vertical.decrease();
                    } else if (root.selectedIndex > 0) {
                        root.selectedIndex--;
                        listView.positionViewAtIndex(root.selectedIndex, ListView.Contain);
                    }
                }

                function handleDown() {
                    if (root.activeWindow === 1) {
                        previewScrollView.ScrollBar.vertical.increase();
                    } else if (root.selectedIndex < root.filteredEntries.length - 1) {
                        root.selectedIndex++;
                        listView.positionViewAtIndex(root.selectedIndex, ListView.Contain);
                    }
                }

                function handleEscape() {
                    win.closePopup();
                }

                function handleReturn() {
                    root.copyEntry(root.selectedEntry, true);
                }

                function handleTab() {
                    if (root.activeWindow === 0) {
                        if (win.showPreview)
                            root.activeWindow = 1;
                    } else {
                        root.activeWindow = 0;
                    }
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

                    function onActiveWindowChanged() {
                        if (root.activeWindow === 0) {
                            searchInput.forceActiveFocus();
                        } else if (root.activeWindow === 1) {
                            if (win.showPreview)
                                mainContainer.forceActiveFocus();
                            else
                                root.activeWindow = 0;
                        }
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

                // Bridges the top-bar seam across the gap between preview and main cards in floating mode
                Rectangle {
                    visible: barAttachment.expanded && theme.floatingMode && win.showPreview
                    x: cardViewport.x + win.previewWidth - 1
                    y: 0
                    width: win.paneGap + 2
                    height: 1
                    color: theme.accent
                    opacity: win.animOpacity * win.animProgress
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

                        // Main Container (list card): left in tiling, right in floating
                        Rectangle {
                            id: mainContainer

                            anchors.left: theme.floatingMode ? undefined : parent.left
                            anchors.right: theme.floatingMode ? parent.right : undefined
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            anchors.leftMargin: !theme.floatingMode && barAttachment.expanded ? -1 : 0
                            anchors.topMargin: theme.floatingMode && barAttachment.expanded ? -1 : 0
                            width: win.mainWidth + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                            opacity: (root.activeWindow === 0) ? win.animOpacity : win.animOpacity * 0.5
                            color: theme.popupBgColor
                            border.width: 1
                            border.color: theme.accent
                            radius: 0
                            focus: true

                            Behavior on opacity {
                                NumberAnimation {
                                    duration: 120
                                }
                            }

                            Keys.onPressed: event => {
                                if (event.key === Qt.Key_Tab) {
                                    win.handleTab();
                                    event.accepted = true;
                                } else if (event.key === Qt.Key_Up || (event.key === Qt.Key_P && (event.modifiers & Qt.ControlModifier))) {
                                    win.handleUp();
                                    event.accepted = true;
                                } else if (event.key === Qt.Key_Down || (event.key === Qt.Key_N && (event.modifiers & Qt.ControlModifier))) {
                                    win.handleDown();
                                    event.accepted = true;
                                } else if (event.key === Qt.Key_Escape) {
                                    win.handleEscape();
                                    event.accepted = true;
                                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                    if (event.modifiers & Qt.ShiftModifier)
                                        root.openEntry();
                                    else
                                        win.handleReturn();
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
                                        text: "󰅌"
                                        color: theme.accent
                                        font.family: root.fontName
                                        font.pixelSize: 11
                                        renderType: Text.NativeRendering
                                    }

                                    Text {
                                        text: "clipboard"
                                        color: theme.accent
                                        font.family: root.fontName
                                        font.pixelSize: 10
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                        Layout.fillWidth: true
                                    }

                                    Text {
                                        text: root.filteredEntries.length + " items"
                                        font.family: root.fontName
                                        font.pixelSize: 8
                                        color: Qt.alpha(theme.accent, 0.72)
                                        renderType: Text.NativeRendering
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
                                        anchors.leftMargin: 3
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.verticalCenterOffset: -1
                                        width: 12
                                        horizontalAlignment: Text.AlignHCenter
                                        text: ""
                                        color: (root.activeWindow === 0 && searchInput.activeFocus && searchInput.text !== "") ? theme.accent : Qt.alpha(theme.accent, 0.65)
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
                                        anchors.leftMargin: 5
                                        anchors.right: clearSearchBtn.visible ? clearSearchBtn.left : parent.right
                                        anchors.rightMargin: clearSearchBtn.visible ? 4 : 0
                                        anchors.top: parent.top
                                        anchors.bottom: parent.bottom
                                        anchors.bottomMargin: 2
                                        verticalAlignment: TextInput.AlignVCenter
                                        color: theme.accent
                                        selectionColor: Qt.alpha(theme.accent, 0.3)
                                        selectedTextColor: theme.accent
                                        font.family: root.fontName
                                        font.pointSize: 8
                                        focus: root.activeWindow === 0
                                        clip: true
                                        onTextChanged: {
                                            root.searchQuery = text.toLowerCase();
                                            root.filterEntries(false);
                                        }
                                        Keys.onPressed: event => {
                                            if (event.key === Qt.Key_Tab) {
                                                win.handleTab();
                                                event.accepted = true;
                                            } else if (event.key === Qt.Key_Up || (event.key === Qt.Key_P && (event.modifiers & Qt.ControlModifier))) {
                                                win.handleUp();
                                                event.accepted = true;
                                            } else if (event.key === Qt.Key_Down || (event.key === Qt.Key_N && (event.modifiers & Qt.ControlModifier))) {
                                                win.handleDown();
                                                event.accepted = true;
                                            } else if (event.key === Qt.Key_Escape) {
                                                win.handleEscape();
                                                event.accepted = true;
                                            } else if (event.key === Qt.Key_U && (event.modifiers & Qt.ControlModifier)) {
                                                searchInput.text = "";
                                                event.accepted = true;
                                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                                if (event.modifiers & Qt.ShiftModifier)
                                                    root.openEntry();
                                                else
                                                    win.handleReturn();
                                                event.accepted = true;
                                            } else if (event.key === Qt.Key_Delete) {
                                                root.deleteEntry(root.selectedEntry);
                                                event.accepted = true;
                                            }
                                        }

                                        Text {
                                            text: "search clipboard..."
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
                                        id: clearSearchBtn

                                        visible: searchInput.text !== ""
                                        anchors.right: parent.right
                                        anchors.rightMargin: 2
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.verticalCenterOffset: -1
                                        width: 14
                                        height: 14
                                        color: clearSearchMouse.containsMouse ? Qt.alpha(theme.accent, 0.15) : "transparent"

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰅖"
                                            color: clearSearchMouse.containsMouse ? theme.accent : Qt.alpha(theme.accent, 0.65)
                                            font.family: root.fontName
                                            font.pixelSize: 9
                                            renderType: Text.NativeRendering
                                        }

                                        MouseArea {
                                            id: clearSearchMouse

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
                                        color: (root.activeWindow === 0 && searchInput.activeFocus) ? theme.accent : Qt.alpha(theme.accent, 0.4)

                                        Behavior on color {
                                            ColorAnimation {
                                                duration: 150
                                                easing.type: Easing.OutQuad
                                            }
                                        }
                                    }
                                }

                                // Entries list + empty state
                                Item {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true

                                    ListView {
                                        id: listView

                                        anchors.fill: parent
                                        clip: true
                                        model: root.filteredEntries
                                        spacing: 2
                                        visible: root.filteredEntries.length > 0

                                        delegate: Rectangle {
                                            id: entryCard

                                            required property var modelData
                                            required property int index
                                            readonly property bool isSelected: root.selectedIndex === entryCard.index
                                            readonly property string previewType: root.getPreviewType(entryCard.modelData)
                                            readonly property string entryId: root.getEntryId(entryCard.modelData)
                                            readonly property string entryText: root.getEntryText(entryCard.modelData)
                                            readonly property bool previewAvailable: root.hasPreview(entryCard.modelData)

                                            width: listView.width
                                            height: previewType === "image" ? 42 : Math.max(21, Math.ceil(entryLabel.implicitHeight) + 8)
                                            color: isSelected ? Qt.alpha(theme.accent, 0.12) : "transparent"
                                            border.width: 0
                                            radius: 0

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 100
                                                }
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onEntered: root.selectedIndex = entryCard.index
                                                onClicked: root.copyEntry(entryCard.modelData)
                                            }

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 4
                                                anchors.rightMargin: 4
                                                spacing: 5

                                                // Kind icon for text/file/url entries
                                                Text {
                                                    visible: entryCard.previewType === "text"
                                                    text: root.entryKindIcon(entryCard.modelData)
                                                    color: entryCard.isSelected ? theme.accent : Qt.alpha(theme.accent, 0.6)
                                                    font.family: root.fontName
                                                    font.pixelSize: 9
                                                    renderType: Text.NativeRendering
                                                    Layout.alignment: Qt.AlignTop
                                                    Layout.topMargin: 5
                                                }

                                                // Image thumbnail or text preview
                                                Item {
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true

                                                    Rectangle {
                                                        visible: entryCard.previewType === "image"
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        anchors.left: parent.left
                                                        width: Math.min(parent.width, 64)
                                                        height: parent.height - 4
                                                        color: Qt.alpha(theme.bg_dark, 0.75)
                                                        border.width: 1
                                                        border.color: Qt.alpha(theme.accent, entryCard.isSelected ? 0.55 : 0.25)

                                                        Image {
                                                            id: thumbImg

                                                            anchors.fill: parent
                                                            anchors.margins: 2
                                                            fillMode: Image.PreserveAspectFit
                                                            source: root.imagePreview(entryCard.entryId)
                                                            cache: false
                                                        }

                                                        Text {
                                                            visible: thumbImg.status !== Image.Ready
                                                            anchors.centerIn: parent
                                                            text: "󰋩"
                                                            color: Qt.alpha(theme.accent, 0.55)
                                                            font.family: root.fontName
                                                            font.pixelSize: 12
                                                            renderType: Text.NativeRendering
                                                        }
                                                    }

                                                    Text {
                                                        visible: entryCard.previewType === "image"
                                                        anchors.left: parent.left
                                                        anchors.leftMargin: 70
                                                        anchors.right: parent.right
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        text: "image #" + entryCard.entryId
                                                        color: entryCard.isSelected ? theme.accent : Qt.alpha(theme.accent, 0.72)
                                                        font.family: root.fontName
                                                        font.pixelSize: 8
                                                        elide: Text.ElideRight
                                                        renderType: Text.NativeRendering
                                                    }

                                                    Text {
                                                        id: entryLabel

                                                        visible: entryCard.previewType === "text"
                                                        anchors.left: parent.left
                                                        anchors.right: parent.right
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        text: entryCard.entryText.toLowerCase()
                                                        color: entryCard.isSelected ? theme.accent : Qt.alpha(theme.accent, 0.72)
                                                        font.family: root.fontName
                                                        font.pixelSize: 9
                                                        elide: Text.ElideRight
                                                        wrapMode: Text.Wrap
                                                        maximumLineCount: 3
                                                        renderType: Text.NativeRendering

                                                        Behavior on color {
                                                            ColorAnimation {
                                                                duration: 100
                                                            }
                                                        }
                                                    }
                                                }

                                                // Inline delete icon on selected row
                                                Item {
                                                    visible: entryCard.isSelected
                                                    Layout.preferredWidth: 14
                                                    Layout.preferredHeight: 14
                                                    Layout.alignment: entryCard.previewType === "image" ? Qt.AlignVCenter : Qt.AlignTop
                                                    Layout.topMargin: entryCard.previewType === "image" ? 0 : 3

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "󰆴"
                                                        color: delEntryMouse.containsMouse ? theme.error : Qt.alpha(theme.accent, 0.65)
                                                        font.family: root.fontName
                                                        font.pixelSize: 9
                                                        renderType: Text.NativeRendering
                                                    }

                                                    MouseArea {
                                                        id: delEntryMouse

                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onEntered: root.selectedIndex = entryCard.index
                                                        onClicked: root.deleteEntry(entryCard.modelData)
                                                    }
                                                }

                                                // Preview indicator
                                                Text {
                                                    text: "󰍜"
                                                    color: entryCard.isSelected ? theme.accent : Qt.alpha(theme.accent, 0.55)
                                                    font.family: root.fontName
                                                    font.pixelSize: 9
                                                    visible: entryCard.previewAvailable
                                                    renderType: Text.NativeRendering
                                                    Layout.alignment: entryCard.previewType === "image" ? Qt.AlignVCenter : Qt.AlignTop
                                                    Layout.topMargin: entryCard.previewType === "image" ? 0 : 5
                                                }
                                            }
                                        }
                                    }

                                    // Empty state
                                    Column {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        visible: root.filteredEntries.length === 0

                                        Text {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: "󰅌"
                                            color: Qt.alpha(theme.accent, 0.6)
                                            font.family: root.fontName
                                            font.pixelSize: 18
                                            renderType: Text.NativeRendering
                                        }

                                        Text {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: root.rawEntries.length === 0 ? "clipboard is empty" : "no matching entries"
                                            color: Qt.alpha(theme.accent, 0.65)
                                            font.family: root.fontName
                                            font.pixelSize: 9
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }

                                // Subtle divider + bottom actions
                                Rectangle {
                                    Layout.fillWidth: true
                                    height: 1
                                    color: Qt.alpha(theme.accent, 0.16)
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 2
                                    Layout.rightMargin: 2
                                    spacing: 6

                                    Text {
                                        text: win.showPreview ? "tab: preview" : "del: remove"
                                        font.family: root.fontName
                                        font.pixelSize: 8
                                        color: Qt.alpha(theme.accent, 0.55)
                                        renderType: Text.NativeRendering
                                    }

                                    Item {
                                        Layout.fillWidth: true
                                    }

                                    Item {
                                        visible: root.rawEntries.length > 0
                                        Layout.preferredWidth: clearAllRow.implicitWidth
                                        Layout.preferredHeight: clearAllRow.implicitHeight

                                        Row {
                                            id: clearAllRow

                                            spacing: 4

                                            Text {
                                                text: "󰃢"
                                                font.family: root.fontName
                                                font.pixelSize: 9
                                                color: clearAllMouseArea.containsMouse ? theme.error : Qt.alpha(theme.accent, 0.65)
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            Text {
                                                text: "clear all"
                                                font.family: root.fontName
                                                font.pixelSize: 8
                                                color: clearAllMouseArea.containsMouse ? theme.error : Qt.alpha(theme.accent, 0.72)
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                        }

                                        MouseArea {
                                            id: clearAllMouseArea

                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: wipeProc.running = true
                                        }
                                    }
                                }
                            }
                        }

                        // Preview Container: right in tiling, left in floating
                        Rectangle {
                            id: previewContainer

                            anchors.right: theme.floatingMode ? undefined : parent.right
                            anchors.left: theme.floatingMode ? parent.left : undefined
                            anchors.top: parent.top
                            anchors.topMargin: theme.floatingMode && barAttachment.expanded ? -1 : 0
                            height: Math.min(win.cardHeight, previewLayout.implicitHeight + 12) + (theme.floatingMode ? 1 : 0)
                            width: win.previewWidth
                            opacity: win.showPreview ? ((root.activeWindow === 1) ? win.animOpacity : win.animOpacity * 0.85) : 0
                            visible: opacity > 0
                            color: theme.popupBgColor
                            border.width: 1
                            border.color: (root.activeWindow === 1) ? theme.accent : Qt.alpha(theme.accent, 0.65)
                            radius: 0

                            Behavior on opacity {
                                NumberAnimation {
                                    duration: 120
                                }
                            }

                            Behavior on border.color {
                                ColorAnimation {
                                    duration: 120
                                }
                            }

                            ColumnLayout {
                                id: previewLayout

                                anchors.fill: parent
                                anchors.margins: 6
                                anchors.topMargin: theme.floatingMode ? 7 : 6
                                spacing: 5

                                // Header (Title & Type)
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6

                                    Text {
                                        text: "󰈈"
                                        color: theme.accent
                                        font.family: root.fontName
                                        font.pixelSize: 10
                                        renderType: Text.NativeRendering
                                    }

                                    Text {
                                        text: "preview"
                                        color: theme.accent
                                        font.family: root.fontName
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                    }

                                    Item {
                                        Layout.fillWidth: true
                                    }

                                    Text {
                                        text: {
                                            if (!root.selectedEntry)
                                                return "";
                                            if (root.getPreviewType(root.selectedEntry) === "image")
                                                return "image";
                                            var text = root.getEntryText(root.selectedEntry);
                                            if (root.isFile(text))
                                                return "file";
                                            return text.length + " chars";
                                        }
                                        color: Qt.alpha(theme.accent, 0.72)
                                        font.family: root.fontName
                                        font.pixelSize: 8
                                        renderType: Text.NativeRendering
                                    }
                                }

                                // Content Preview Area
                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: {
                                        if (!root.selectedEntry)
                                            return 20;
                                        if (root.getPreviewType(root.selectedEntry) === "image")
                                            return Math.min(180, win.cardHeight - 60);
                                        return Math.min(win.cardHeight - 60, Math.max(44, previewText.implicitHeight + 12));
                                    }
                                    color: Qt.alpha(theme.bg_dark, 0.72)
                                    border.width: 1
                                    border.color: Qt.alpha(theme.accent, 0.18)
                                    radius: 0
                                    clip: true

                                    // 1. Image Preview
                                    Image {
                                        anchors.fill: parent
                                        anchors.margins: 4
                                        fillMode: Image.PreserveAspectFit
                                        horizontalAlignment: Image.AlignHCenter
                                        verticalAlignment: Image.AlignVCenter
                                        visible: root.selectedEntry !== "" && root.getPreviewType(root.selectedEntry) === "image"
                                        source: root.selectedEntry !== "" ? root.imagePreview(root.getEntryId(root.selectedEntry)) : ""
                                        cache: false
                                    }

                                    // 2. Text Preview Scrollable
                                    ScrollView {
                                        id: previewScrollView

                                        anchors.fill: parent
                                        anchors.margins: 4
                                        clip: true
                                        visible: root.selectedEntry !== "" && root.getPreviewType(root.selectedEntry) === "text"

                                        Text {
                                            id: previewText

                                            width: previewContainer.width - 24
                                            text: root.currentPreviewText
                                            color: Qt.alpha(theme.accent, 0.92)
                                            font.family: root.fontName
                                            font.pixelSize: 9
                                            wrapMode: Text.WrapAnywhere
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }

                                // Actions / Meta Row
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 10

                                    Text {
                                        text: {
                                            if (!root.selectedEntry)
                                                return "";
                                            var text = root.getEntryText(root.selectedEntry);
                                            if (root.getPreviewType(root.selectedEntry) === "image")
                                                return "png thumbnail";
                                            if (root.isFile(text))
                                                return "file path";
                                            return root.getLineCount(text) + " lines • " + root.getWordCount(text) + " words";
                                        }
                                        color: Qt.alpha(theme.accent, 0.65)
                                        font.family: root.fontName
                                        font.pixelSize: 8
                                        renderType: Text.NativeRendering
                                    }

                                    Item {
                                        Layout.fillWidth: true
                                    }

                                    // "open" for files or URLs or images
                                    Item {
                                        visible: root.selectedEntry !== "" && (root.getPreviewType(root.selectedEntry) === "image" || root.isFile(root.getEntryText(root.selectedEntry)) || root.isUrl(root.getEntryText(root.selectedEntry)))
                                        Layout.preferredWidth: openBtnRow.implicitWidth
                                        Layout.preferredHeight: openBtnRow.implicitHeight

                                        Row {
                                            id: openBtnRow

                                            spacing: 3

                                            Text {
                                                text: "󰏌"
                                                font.family: root.fontName
                                                font.pixelSize: 9
                                                color: openBtnMouse.containsMouse ? theme.accent : Qt.alpha(theme.accent, 0.72)
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            Text {
                                                text: "open"
                                                font.family: root.fontName
                                                font.pixelSize: 8
                                                font.bold: openBtnMouse.containsMouse
                                                color: openBtnMouse.containsMouse ? theme.accent : Qt.alpha(theme.accent, 0.72)
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                        }

                                        MouseArea {
                                            id: openBtnMouse

                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.openEntry()
                                        }
                                    }

                                    // "location" for files
                                    Item {
                                        visible: root.selectedEntry !== "" && root.isFile(root.getEntryText(root.selectedEntry))
                                        Layout.preferredWidth: fileLocRow.implicitWidth
                                        Layout.preferredHeight: fileLocRow.implicitHeight

                                        Row {
                                            id: fileLocRow

                                            spacing: 3

                                            Text {
                                                text: "󰉋"
                                                font.family: root.fontName
                                                font.pixelSize: 9
                                                color: fileLocMouse.containsMouse ? theme.accent : Qt.alpha(theme.accent, 0.72)
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            Text {
                                                text: "location"
                                                font.family: root.fontName
                                                font.pixelSize: 8
                                                font.bold: fileLocMouse.containsMouse
                                                color: fileLocMouse.containsMouse ? theme.accent : Qt.alpha(theme.accent, 0.72)
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                        }

                                        MouseArea {
                                            id: fileLocMouse

                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                if (root.selectedEntry) {
                                                    var path = root.cleanFilePath(root.getEntryText(root.selectedEntry));
                                                    Quickshell.execDetached(["xdg-open", path]);
                                                }
                                            }
                                        }
                                    }

                                    // "copy" button
                                    Item {
                                        Layout.preferredWidth: copyBtnRow.implicitWidth
                                        Layout.preferredHeight: copyBtnRow.implicitHeight

                                        Row {
                                            id: copyBtnRow

                                            spacing: 3

                                            Text {
                                                text: "󰆏"
                                                font.family: root.fontName
                                                font.pixelSize: 9
                                                color: copyBtnMouse.containsMouse ? theme.accent : Qt.alpha(theme.accent, 0.78)
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            Text {
                                                text: "copy"
                                                font.family: root.fontName
                                                font.pixelSize: 8
                                                font.bold: true
                                                color: copyBtnMouse.containsMouse ? theme.accent : Qt.alpha(theme.accent, 0.78)
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                        }

                                        MouseArea {
                                            id: copyBtnMouse

                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.copyEntry(root.selectedEntry)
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
