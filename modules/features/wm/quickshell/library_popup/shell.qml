pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar
import "look.js" as Look

PanelWindow {
    id: popup

    readonly property string fontFamily: "FiraCode Nerd Font"
    readonly property string launchScreen: Quickshell.env("QS_LIBRARY_SCREEN") || Hyprland.focusedMonitor?.name || ""
    readonly property bool floating: systemTheme.floatingMode
    readonly property string homeDir: Quickshell.env("HOME") || "/home/parazeeknova"
    readonly property string libraryDir: Quickshell.env("QS_LIBRARY_DIR") || (homeDir + "/Documents/Library")
    readonly property string libraryDirShort: libraryDir.startsWith(homeDir) ? "~" + libraryDir.slice(homeDir.length) : libraryDir
    readonly property int screenW: screen?.width ?? 1280
    readonly property int screenH: screen?.height ?? 800
    // Floating uses (nearly) the full screen width for the single
    // shelf row; tiling caps itself at 720 below. While a book is open
    // the card grows just enough for the spread, then shrinks back.
    readonly property int maxCardW: screenW - 48
    readonly property int maxCardH: screenH - 72
    readonly property int shelfCardWidth: floating ? maxCardW : Math.max(300, Math.min(720, screenW - 48, Math.max(books.length ? 300 : 420, shelfContentW)))
    // Vertical shelf is one scrollable column; its card height is capped
    // well below full screen so the popup stays a compact panel.
    readonly property int verticalMaxH: Math.min(maxCardH, Math.round(screenH * 0.62))
    readonly property int shelfCardHeight: Math.max(170, Math.min(floating ? maxCardH : verticalMaxH, 28 + 30 + shelfContentH + 12))
    readonly property real desiredCoverH: Math.min(340, maxCardH - 96)
    readonly property real desiredCoverW: desiredCoverH / 1.42
    readonly property int openCardWidth: Math.min(floating ? maxCardW : Math.min(720, screenW - 48), Math.max(shelfCardWidth, Math.round(2 * desiredCoverW) + 96))
    readonly property int openCardHeight: Math.min(maxCardH, Math.max(shelfCardHeight, Math.round(desiredCoverH) + 96))
    readonly property int targetCardWidth: bookOpen.isOpen ? openCardWidth : shelfCardWidth
    readonly property int targetCardHeight: bookOpen.isOpen ? openCardHeight : shelfCardHeight
    property int cardWidth: targetCardWidth
    property int cardHeight: targetCardHeight

    Behavior on cardWidth {
        NumberAnimation {
            duration: 420
            easing.type: Easing.InOutCubic
        }
    }

    Behavior on cardHeight {
        NumberAnimation {
            duration: 420
            easing.type: Easing.InOutCubic
        }
    }

    readonly property int maxColH: verticalMaxH

    property var books: []
    property string query: ""
    property bool loaded: false
    property var placed: []
    property var shelfLabels: []
    property int shelfCols: 0
    property var shelfColFills: []
    property int shelfContentH: 0
    property int shelfContentW: 0
    property int shelfArea: 240
    property int shelfPitch: 277
    property int shelfColW: 240
    property var categories: []
    property bool scanError: false
    property int kbIndex: 0
    property string openId: ""
    property bool closing: false
    property bool pendingClose: false
    property bool entranceDone: false
    property real slide: 1
    readonly property int autoOpenIndex: {
        const raw = Quickshell.env("QS_LIBRARY_AUTOOPEN");
        return raw ? parseInt(raw) : -1;
    }
    property bool autoOpened: false
    property string converseError: ""

    screen: Quickshell.screens.find(candidate => candidate.name === launchScreen) ?? Quickshell.screens[0]
    // Constant surface size: the card grows/shrinks inside the window
    // (masked to the card rect), so resize never goes through compositor
    // surface reconfigures, which stepped visibly during animation.
    implicitWidth: floating ? screenW : Math.min(720, screenW - 48) + 1
    implicitHeight: screenH
    color: "transparent"
    anchors {
        left: true
        top: true
        right: floating
        bottom: !floating
    }
    margins {
        left: floating ? 2 : 23
        top: floating ? 19 : 2
        right: floating ? 2 : 0
        bottom: floating ? 0 : 2
    }
    exclusionMode: PanelWindow.ExclusionMode.Ignore
    focusable: true
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: floating ? "quickshell-attached-top" : "quickshell-attached"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
    mask: Region {
        item: viewport
    }

    Component.onCompleted: {
        enter.start();
        refresh();
    }

    Theme {
        id: systemTheme
    }

    IpcHandler {
        target: "library_popup"
        function close() {
            popup.closePopup();
        }
    }

    function closePopup() {
        if (closing)
            return;
        if (bookOpen.isOpen) {
            pendingClose = true;
            bookOpen.closeBook();
            return;
        }
        closing = true;
        leave.start();
    }

    NumberAnimation {
        id: enter
        target: popup
        property: "slide"
        to: 0
        duration: 185
        easing.type: Easing.OutCubic
    }

    NumberAnimation {
        id: leave
        target: popup
        property: "slide"
        to: 1
        duration: 145
        easing.type: Easing.InCubic
        onFinished: Qt.quit()
    }

    function refresh() {
        if (!scanProc.running)
            scanProc.running = true;
    }

    function converse(book) {
        if (!book?.path || converseProc.running)
            return;
        popup.converseError = "";
        var script = ['call_tutor() { quickshell -c apos_popup ipc call apos_popup converse "$1" >/dev/null 2>&1; }', 'call_tutor "$1" && exit 0', 'quickshell --no-duplicate --daemonize --config apos_popup >/dev/null 2>&1 || true', 'for i in $(seq 1 40); do call_tutor "$1" && exit 0; sleep 0.2; done', 'exit 1'].join("\n");
        converseProc.command = ["sh", "-c", script, "sh", book.path];
        converseProc.running = true;
    }

    Process {
        id: converseProc

        onExited: code => {
            if (code === 0)
                popup.closePopup();
            else
                popup.converseError = "Could not open Book Tutor";
        }
    }

    function filteredBooks() {
        const q = query.trim().toLowerCase();
        if (!q)
            return books;
        return books.filter(b => (b.title + " " + b.author + " " + b.category).toLowerCase().includes(q));
    }

    function relayout() {
        const list = filteredBooks();
        let result;
        if (floating) {
            result = Look.layoutBooks(list);
            shelfCols = 0;
            shelfColFills = [];
            shelfContentW = result.contentWidth;
            shelfArea = result.area;
            shelfPitch = result.pitch;
        } else {
            result = Look.layoutBooksVertical(list);
            shelfCols = result.cols;
            shelfColFills = result.colFills;
            shelfContentW = result.contentWidth;
            shelfColW = result.colW;
        }
        const seen = {};
        const cats = [];
        for (let i = 0; i < books.length; i++) {
            if (!seen[books[i].category]) {
                seen[books[i].category] = true;
                cats.push(books[i].category);
            }
        }
        cats.sort((a, b) => {
            if (a === "Unsorted")
                return 1;
            if (b === "Unsorted")
                return -1;
            return a.toLowerCase() < b.toLowerCase() ? -1 : 1;
        });
        categories = cats;
        placed = result.items;
        shelfLabels = result.labels;
        shelfContentH = result.contentHeight;
        if (kbIndex >= placed.length)
            kbIndex = Math.max(0, placed.length - 1);
        if (!entranceDone)
            entranceTimer.start();
        if (autoOpenIndex >= 0 && !autoOpened && placed.length > autoOpenIndex)
            autoTimer.start();
    }

    Timer {
        id: entranceTimer
        interval: 1000
        onTriggered: popup.entranceDone = true
    }

    // Spine fades back in shortly after the book lands, once the card
    // shrink is under way, instead of popping against the moving card.
    Timer {
        id: restoreTimer
        interval: 200
        onTriggered: popup.openId = ""
    }

    Timer {
        id: autoTimer
        interval: 900
        onTriggered: {
            if (!popup.autoOpened) {
                popup.autoOpened = true;
                popup.openAt(popup.autoOpenIndex);
            }
        }
    }

    readonly property string helperPath: Qt.resolvedUrl("get_library_list").toString().replace(/^file:\/\//, "")
    // Prefer a locally built helper (cargo release in the checkout) over
    // the system runtime, which lags until the next system rebuild.
    function helperCommand(args) {
        const localBin = homeDir + "/apostrophe/apos/target/release/get_library_list";
        const script = "BIN=\"" + localBin + "\"; [ -x \"$BIN\" ] || BIN=\"$1\"; shift; exec \"$BIN\" \"$@\"";
        return ["bash", "-c", script, "sh", helperPath].concat(args);
    }

    Process {
        id: favProc

        stdout: StdioCollector {
            onStreamFinished: popup.refresh()
        }
    }

    Process {
        id: moveProc

        stdout: StdioCollector {
            onStreamFinished: {
                bookOpen.closeBook();
                popup.refresh();
            }
        }
    }

    Process {
        id: scanProc
        command: popup.helperCommand([popup.libraryDir])
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const parsed = JSON.parse(text);
                    popup.books = Array.isArray(parsed) ? parsed : [];
                    popup.scanError = false;
                } catch (e) {
                    popup.scanError = true;
                    console.warn("Failed to parse library list: " + e);
                }
                popup.loaded = true;
                popup.relayout();
            }
        }
    }

    Timer {
        interval: 12000
        repeat: true
        running: true
        onTriggered: {
            if (!bookOpen.isOpen)
                popup.refresh();
        }
    }

    function openAt(index) {
        if (index < 0 || index >= placed.length)
            return;
        kbIndex = index;
        const item = placed[index];
        const spine = shelfRepeater.itemAt(index);
        if (!spine)
            return;
        const pos = spine.mapToItem(bookOpen, 0, 0);
        openId = item.book.id;
        bookOpen.openBook(item.book, item.look, {
            x: pos.x,
            y: pos.y,
            w: spine.width,
            h: spine.height,
            zrot: floating ? 0 : 90,
            openW: popup.openCardWidth,
            openH: popup.openCardHeight
        });
    }

    function scrollCurrentIntoView() {
        if (kbIndex < 0 || kbIndex >= placed.length)
            return;
        if (!floating) {
            const top = placed[kbIndex].y;
            const extent = placed[kbIndex].look.w;
            if (top < shelfFlick.contentY)
                shelfFlick.contentY = Math.max(0, top - 8);
            else if (top + extent > shelfFlick.contentY + shelfFlick.height)
                shelfFlick.contentY = Math.min(Math.max(0, shelfFlick.contentHeight - shelfFlick.height), top - shelfFlick.height + extent + 8);
            return;
        }
        const left = placed[kbIndex].x;
        const extent = placed[kbIndex].look.w;
        if (left < shelfFlick.contentX)
            shelfFlick.contentX = Math.max(0, left - 8);
        else if (left + extent > shelfFlick.contentX + shelfFlick.width)
            shelfFlick.contentX = Math.min(Math.max(0, shelfFlick.contentWidth - shelfFlick.width), left - shelfFlick.width + extent + 8);
    }

    HyprlandFocusGrab {
        active: !popup.closing
        windows: [popup]
        onCleared: popup.closePopup()
    }

    Bar.BarAttachment {
        id: barAttachment
        screenName: popup.screen?.name ?? ""
    }

    // Seam lines along the bar edge, from the card corners to the edges.
    Rectangle {
        visible: barAttachment.expanded
        readonly property real fullLen: Math.max(0, floating ? (viewport.x + 1) : (viewport.y + 1))
        readonly property real curLen: fullLen * (1 - popup.slide)

        x: floating ? (viewport.x + 1 - curLen) : 0
        y: floating ? 0 : (viewport.y + 1 - curLen)
        width: floating ? curLen : 1
        height: floating ? 1 : curLen
        color: systemTheme.accent
    }

    Rectangle {
        visible: barAttachment.expanded
        readonly property real startPos: floating ? (viewport.x + viewport.width - 1) : (viewport.y + viewport.height - 1)
        readonly property real fullLen: Math.max(0, (floating ? popup.width : popup.height) - startPos)
        readonly property real curLen: fullLen * (1 - popup.slide)

        x: floating ? startPos : 0
        y: floating ? 0 : startPos
        width: floating ? curLen : 1
        height: floating ? 1 : curLen
        color: systemTheme.accent
    }

    Item {
        id: viewport
        x: floating ? Math.round((parent.width - popup.cardWidth) / 2) : 1
        y: floating ? 1 : Math.round((parent.height - popup.cardHeight) / 2)
        width: popup.cardWidth
        height: popup.cardHeight
        clip: true

        Rectangle {
            id: cardRect
            anchors.fill: parent
            anchors.leftMargin: !floating && barAttachment.expanded ? -1 : 0
            anchors.topMargin: floating && barAttachment.expanded ? -1 : 0
            color: systemTheme.popupBgColor
            border.width: 1
            border.color: systemTheme.accent
            radius: 0
            opacity: 1 - popup.slide * 0.45
            enabled: !popup.closing
            transform: Translate {
                x: popup.floating ? 0 : -popup.slide * viewport.width
                y: popup.floating ? -popup.slide * viewport.height : 0
            }
            focus: true
            Component.onCompleted: forceActiveFocus()
            Keys.onEscapePressed: {
                if (bookOpen.isOpen)
                    bookOpen.closeBook();
                else
                    popup.closePopup();
            }
            Keys.onPressed: event => {
                if (event.text === "/" && !bookOpen.isOpen) {
                    searchField.forceActiveFocus();
                    event.accepted = true;
                }
            }
            Keys.onLeftPressed: {
                if (!bookOpen.isOpen && popup.placed.length > 0) {
                    popup.kbIndex = Math.max(0, popup.kbIndex - 1);
                    popup.scrollCurrentIntoView();
                }
            }
            Keys.onRightPressed: {
                if (!bookOpen.isOpen && popup.placed.length > 0) {
                    popup.kbIndex = Math.min(popup.placed.length - 1, popup.kbIndex + 1);
                    popup.scrollCurrentIntoView();
                }
            }
            Keys.onDownPressed: {
                if (!bookOpen.isOpen && popup.placed.length > 0) {
                    popup.kbIndex = Math.min(popup.placed.length - 1, popup.kbIndex + 1);
                    popup.scrollCurrentIntoView();
                }
            }
            Keys.onUpPressed: {
                if (!bookOpen.isOpen && popup.placed.length > 0) {
                    popup.kbIndex = Math.max(0, popup.kbIndex - 1);
                    popup.scrollCurrentIntoView();
                }
            }
            Keys.onReturnPressed: {
                if (bookOpen.isOpen) {
                    Quickshell.execDetached(["xdg-open", bookOpen.book.path]);
                    bookOpen.closeBook();
                } else {
                    popup.openAt(popup.kbIndex);
                }
            }
            Keys.onEnterPressed: {
                if (bookOpen.isOpen) {
                    Quickshell.execDetached(["xdg-open", bookOpen.book.path]);
                    bookOpen.closeBook();
                } else {
                    popup.openAt(popup.kbIndex);
                }
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 1
                spacing: 0

                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 28
                    Layout.leftMargin: 8
                    Layout.rightMargin: 8
                    spacing: 7

                    Text {
                        text: "\uf02d"
                        color: systemTheme.accent
                        font.family: popup.fontFamily
                        font.pixelSize: 13
                    }

                    Text {
                        text: "Library"
                        color: systemTheme.accent
                        font.family: popup.fontFamily
                        font.pixelSize: 11
                        font.bold: true
                    }

                    Item {
                        Layout.fillWidth: true
                    }

                    Text {
                        Layout.maximumWidth: popup.floating ? 9999 : 200
                        Layout.minimumWidth: 0
                        text: !popup.loaded ? "" : popup.scanError ? "scan failed" : popup.query.trim() !== "" ? (popup.placed.length + " of " + popup.books.length) : (popup.books.length + (popup.books.length === 1 ? " book" : " books") + (popup.floating ? " · " + popup.libraryDirShort : ""))
                        color: popup.scanError ? systemTheme.error : systemTheme.secondary
                        font.family: popup.fontFamily
                        font.pixelSize: 10
                        elide: Text.ElideRight
                    }
                }

                Controls.TextField {
                    id: searchField
                    Layout.fillWidth: true
                    Layout.preferredHeight: 26
                    Layout.leftMargin: 8
                    Layout.rightMargin: 8
                    Layout.bottomMargin: 4
                    selectByMouse: true
                    hoverEnabled: true
                    placeholderText: "Search library"
                    placeholderTextColor: Qt.alpha(systemTheme.fg, 0.58)
                    color: systemTheme.fg
                    selectionColor: systemTheme.accent
                    selectedTextColor: systemTheme.bg
                    font.family: popup.fontFamily
                    font.pixelSize: 11
                    leftPadding: 21
                    rightPadding: clearSearch.visible ? 23 : 4
                    topPadding: 0
                    bottomPadding: 1
                    maximumLength: 240

                    background: Item {
                        Rectangle {
                            anchors.fill: parent
                            color: Qt.alpha(systemTheme.accent, searchField.activeFocus ? 0.085 : 0.025)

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
                            color: Qt.alpha(systemTheme.accent, 0.3)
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
                                width: searchField.activeFocus ? parent.width : 0
                                height: 1
                                y: 1
                                color: Qt.alpha(systemTheme.accent, 0.75)

                                Behavior on width {
                                    NumberAnimation {
                                        duration: 185
                                        easing.type: Easing.OutCubic
                                    }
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
                        color: systemTheme.accent
                        font.family: popup.fontFamily
                        font.pixelSize: 12
                    }

                    Item {
                        id: clearSearch
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        width: 22
                        height: 22
                        visible: searchField.text.length > 0

                        Text {
                            anchors.centerIn: parent
                            text: "✕"
                            color: systemTheme.fg_light
                            font.family: popup.fontFamily
                            font.pixelSize: 11
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                searchField.text = "";
                                popup.query = "";
                                popup.kbIndex = 0;
                                popup.relayout();
                                searchField.forceActiveFocus();
                            }
                        }
                    }

                    Keys.onEscapePressed: {
                        if (searchField.text.length > 0) {
                            searchField.text = "";
                            popup.query = "";
                            popup.kbIndex = 0;
                            popup.relayout();
                        } else {
                            popup.closePopup();
                        }
                    }
                    Keys.onDownPressed: {
                        if (popup.placed.length > 0) {
                            popup.kbIndex = Math.min(popup.placed.length - 1, popup.kbIndex + 1);
                            popup.scrollCurrentIntoView();
                        }
                    }
                    Keys.onUpPressed: {
                        if (popup.placed.length > 0) {
                            popup.kbIndex = Math.max(0, popup.kbIndex - 1);
                            popup.scrollCurrentIntoView();
                        }
                    }
                    onTextEdited: {
                        popup.query = text;
                        popup.kbIndex = 0;
                        popup.relayout();
                    }
                    onAccepted: {
                        if (popup.placed.length > 0)
                            popup.openAt(popup.kbIndex);
                    }
                }

                Flickable {
                    id: shelfFlick
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: popup.floating ? popup.shelfContentW : Math.max(popup.shelfContentW, width)
                    contentHeight: Math.max(popup.shelfContentH + 8, height)
                    interactive: popup.floating ? popup.shelfContentW > width : popup.shelfContentH + 8 > height
                    boundsBehavior: Flickable.StopAtBounds

                    Item {
                        id: shelfContent
                        width: popup.shelfContentW
                        height: popup.shelfContentH + 8

                        Repeater {
                            // Floating: one plank spanning the whole
                            // single row (modelData = content width).
                            model: popup.floating ? [popup.shelfContentW] : popup.shelfColFills

                            delegate: Item {
                                required property var modelData
                                required property int index
                                x: popup.floating ? Look.PAD : Look.PAD + index * popup.shelfColW
                                y: popup.floating ? popup.shelfArea : 0
                                width: popup.floating ? Math.max(0, modelData - 2 * Look.PAD) : Look.PLANK_H + 4
                                // Vertical plank runs to the rotated bookend's
                                // bottom edge (colFill+36), so the bar meets
                                // the bookend's flat base along its full height.
                                height: popup.floating ? Look.PLANK_H + 4 : modelData + 36

                                Rectangle {
                                    x: 0
                                    y: 0
                                    width: popup.floating ? parent.width : Look.PLANK_H
                                    height: popup.floating ? Look.PLANK_H : parent.height
                                    gradient: Gradient {
                                        orientation: popup.floating ? Gradient.Vertical : Gradient.Horizontal
                                        GradientStop {
                                            position: 0.0
                                            color: "#a3805a"
                                        }
                                        GradientStop {
                                            position: 0.35
                                            color: "#8a6844"
                                        }
                                        GradientStop {
                                            position: 1.0
                                            color: "#5d4630"
                                        }
                                    }
                                }

                                Rectangle {
                                    x: popup.floating ? 0 : Look.PLANK_H
                                    y: popup.floating ? Look.PLANK_H : 0
                                    width: popup.floating ? parent.width : 3
                                    height: popup.floating ? 3 : parent.height
                                    color: Qt.rgba(0, 0, 0, 0.3)
                                }
                            }
                        }

                        // Floating end bookend: caps the single row at
                        // the content end, base flush with plank bottom.
                        Bookend {
                            visible: popup.floating && popup.placed.length > 0
                            x: popup.shelfContentW - Look.PAD - 28
                            y: popup.shelfArea + Look.PLANK_H - 64
                        }

                        Bookend {
                            visible: !popup.floating && popup.placed.length > 0
                            // Rotated 90°: the flat base lands 31px left of
                            // the item centre (x+14), so x-17 is the base;
                            // +17 puts it flush with the plank edge. The
                            // 24px-tall span starts 12px below the last book.
                            x: Look.PAD + Look.PLANK_H + 17
                            y: (popup.shelfColFills.length ? popup.shelfColFills[0] : 0) - 8
                            rotation: 90
                        }

                        Repeater {
                            id: shelfRepeater
                            model: popup.placed

                            delegate: Item {
                                id: wrap
                                required property var modelData
                                required property int index
                                property real enterOffset: popup.entranceDone ? 0 : 22

                                x: modelData.x
                                y: modelData.y - enterOffset
                                width: popup.floating ? modelData.look.w : modelData.look.h
                                height: popup.floating ? modelData.look.h : modelData.look.w
                                z: spineItem.lifted ? 5 : 0

                                Component.onCompleted: {
                                    if (!popup.entranceDone) {
                                        enterAnim.start();
                                    }
                                }

                                SequentialAnimation {
                                    id: enterAnim

                                    PauseAnimation {
                                        duration: wrap.index * 24
                                    }

                                    NumberAnimation {
                                        target: wrap
                                        property: "enterOffset"
                                        from: 22
                                        to: 0
                                        duration: 340
                                        easing.type: Easing.OutCubic
                                    }
                                }

                                BookSpine {
                                    id: spineItem
                                    // Floating: bottom anchored so growth rises from the plank.
                                    // Tiling: shifted so the rotated base stays on the left plank.
                                    x: popup.floating ? (parent.width - width) / 2 : (height - wrap.modelData.look.w) / 2
                                    y: popup.floating ? parent.height - height : (parent.height - height) / 2
                                    rotation: popup.floating ? 0 : 90
                                    verticalMode: !popup.floating
                                    flipText: !popup.floating
                                    book: wrap.modelData.book
                                    look: wrap.modelData.look
                                    themeObj: systemTheme
                                    kbCurrent: popup.kbIndex === wrap.index && popup.placed.length > 1
                                    hiddenOnShelf: popup.openId !== "" && popup.openId === wrap.modelData.book.id
                                    onClicked: popup.openAt(wrap.index)
                                }
                            }
                        }

                        Repeater {
                            model: popup.shelfLabels

                            delegate: Item {
                                id: labelItem
                                required property var modelData
                                width: labelRow.implicitWidth + 16
                                height: labelRow.implicitHeight + 11
                                // Floating: rotate -90° into a vertical strip
                                // like a spine — visual left at modelData.x
                                // (26px of row flow), bottom flush with the
                                // plank bottom (modelData.y + LABEL_H).
                                rotation: popup.floating ? -90 : 0
                                x: popup.floating ? modelData.x + height / 2 - width / 2 : modelData.x
                                y: popup.floating ? modelData.y + Look.LABEL_H - width / 2 - height / 2 : modelData.y

                                // Raised plate in theme tones: tight offset
                                // shadow, bg_light face, light top bevel and
                                // dark bottom bevel for a pressed-metal read.
                                // (No shadow on the rotated floating strip:
                                // its offset would rotate with the plate.)
                                Rectangle {
                                    visible: !popup.floating
                                    x: 1
                                    y: 2
                                    width: parent.width
                                    height: parent.height
                                    radius: 2
                                    color: Qt.rgba(0, 0, 0, 0.35)
                                }

                                Rectangle {
                                    anchors.fill: parent
                                    radius: 2
                                    color: Qt.alpha(systemTheme.bg_light, plateMouse.containsMouse ? 0.68 : 0.52)
                                    border.width: 1
                                    border.color: Qt.alpha(systemTheme.accent, 0.28)

                                    Rectangle {
                                        x: 2
                                        y: 1
                                        width: parent.width - 4
                                        height: 1
                                        color: Qt.alpha(systemTheme.fg, 0.2)
                                    }

                                    Rectangle {
                                        x: 2
                                        y: parent.height - 2
                                        width: parent.width - 4
                                        height: 1
                                        color: Qt.rgba(0, 0, 0, 0.45)
                                    }

                                    Rectangle {
                                        x: 1
                                        y: 2
                                        width: 1
                                        height: parent.height - 4
                                        color: Qt.alpha(systemTheme.fg, 0.1)
                                    }

                                    Rectangle {
                                        x: parent.width - 2
                                        y: 2
                                        width: 1
                                        height: parent.height - 4
                                        color: Qt.rgba(0, 0, 0, 0.28)
                                    }
                                }

                                Row {
                                    id: labelRow
                                    anchors.left: parent.left
                                    anchors.leftMargin: 8
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 7

                                    Text {
                                        text: modelData.glyph || ""
                                        color: systemTheme.accent
                                        font.family: popup.fontFamily
                                        font.pixelSize: 12
                                    }

                                    Text {
                                        text: modelData.text
                                        color: systemTheme.fg
                                        font.family: popup.fontFamily
                                        font.pixelSize: 12
                                        font.weight: Font.Medium
                                    }

                                    Text {
                                        text: modelData.count
                                        color: systemTheme.secondary
                                        font.family: popup.fontFamily
                                        font.pixelSize: 11
                                    }
                                }

                                MouseArea {
                                    id: plateMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (popup.floating) {
                                            shelfScrollXAnim.to = Math.max(0, modelData.x - 8);
                                            shelfScrollXAnim.start();
                                        } else {
                                            shelfScrollAnim.to = Math.max(0, modelData.y - 30);
                                            shelfScrollAnim.start();
                                        }
                                    }
                                }
                            }
                        }

                        NumberAnimation {
                            id: shelfScrollAnim
                            target: shelfFlick
                            property: "contentY"
                            duration: 280
                            easing.type: Easing.OutCubic
                        }

                        NumberAnimation {
                            id: shelfScrollXAnim
                            target: shelfFlick
                            property: "contentX"
                            duration: 280
                            easing.type: Easing.OutCubic
                        }
                    }

                    Column {
                        anchors.centerIn: parent
                        width: 280
                        visible: popup.loaded && popup.placed.length === 0
                        spacing: 10

                        Text {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: "󰍉"
                            color: systemTheme.accent
                            opacity: 0.85
                            font.family: popup.fontFamily
                            font.pixelSize: 20
                        }

                        Text {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: popup.query.trim() !== "" ? "No matches" : "No books here yet"
                            color: systemTheme.fg
                            font.family: popup.fontFamily
                            font.pixelSize: 13
                            font.bold: true
                        }

                        Text {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: popup.query.trim() !== "" ? "Nothing matches \"" + popup.query.trim() + "\"" : "Drop PDFs or EPUBs into " + popup.libraryDirShort + ": folders become shelf categories"
                            color: systemTheme.fg_light
                            font.family: popup.fontFamily
                            font.pixelSize: 11
                            lineHeight: 1.35
                            wrapMode: Text.Wrap
                        }
                    }
                }
            }

            BookOpen {
                id: bookOpen
                anchors.fill: parent
                themeObj: systemTheme
                categories: popup.categories
                converseBusy: converseProc.running
                converseError: popup.converseError
                onConverseRequested: book => popup.converse(book)
                onReadRequested: book => Quickshell.execDetached(["xdg-open", book.path])
                onFavToggled: book => {
                    favProc.command = popup.helperCommand(["fav", book.path, book.favorite ? "1" : "0"]);
                    favProc.running = true;
                }
                onCategoryChanged: (book, category) => {
                    moveProc.command = popup.helperCommand(["move", book.path, popup.libraryDir, category]);
                    moveProc.running = true;
                }
                onClosed: {
                    popup.converseError = "";
                    restoreTimer.restart();
                    if (popup.pendingClose) {
                        popup.pendingClose = false;
                        popup.closePopup();
                    }
                }
            }
        }
    }
}
