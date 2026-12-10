pragma ComponentBehavior: Bound

import QtQuick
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
    readonly property int cardWidth: Math.max(340, Math.min(920, screenW - 48))
    readonly property int cardHeight: Math.max(300, Math.min(screenH - 72, 36 + 24 + shelfContentH + 12))
    readonly property int shelfW: cardWidth - 2

    property var books: []
    property var placed: []
    property var shelfLabels: []
    property int shelfRows: 0
    property int shelfContentH: 0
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

    screen: Quickshell.screens.find(candidate => candidate.name === launchScreen) ?? Quickshell.screens[0]
    implicitWidth: floating ? screenW : cardWidth + 1
    implicitHeight: floating ? cardHeight + 1 : screenH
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

    function relayout() {
        const result = Look.layoutBooks(books, shelfW);
        placed = result.items;
        shelfLabels = result.labels;
        shelfRows = result.rows;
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

    Process {
        id: scanProc
        command: [Qt.resolvedUrl("get_library_list").toString().replace(/^file:\/\//, ""), popup.libraryDir]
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
            w: item.look.w,
            h: item.look.h
        });
    }

    function scrollCurrentIntoView() {
        if (kbIndex < 0 || kbIndex >= placed.length)
            return;
        const top = placed[kbIndex].row * Look.PITCH;
        if (top < shelfFlick.contentY)
            shelfFlick.contentY = Math.max(0, top - 8);
        else if (top + Look.PITCH > shelfFlick.contentY + shelfFlick.height)
            shelfFlick.contentY = Math.min(shelfFlick.contentHeight - shelfFlick.height, top - shelfFlick.height + Look.PITCH + 8);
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
            Keys.onReturnPressed: {
                if (bookOpen.isOpen) {
                    Quickshell.execDetached(["zathura", bookOpen.book.path]);
                    bookOpen.closeBook();
                } else {
                    popup.openAt(popup.kbIndex);
                }
            }
            Keys.onEnterPressed: {
                if (bookOpen.isOpen) {
                    Quickshell.execDetached(["zathura", bookOpen.book.path]);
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
                    Layout.preferredHeight: 36
                    Layout.leftMargin: 14
                    Layout.rightMargin: 14

                    Text {
                        text: "Library"
                        color: systemTheme.fg
                        font.family: popup.fontFamily
                        font.pixelSize: 13
                        font.bold: true
                    }

                    Item {
                        Layout.fillWidth: true
                    }

                    Text {
                        text: popup.scanError ? "scan failed" : (popup.books.length + (popup.books.length === 1 ? " PDF" : " PDFs") + " · " + popup.libraryDirShort)
                        color: popup.scanError ? systemTheme.error : systemTheme.fg_light
                        font.family: popup.fontFamily
                        font.pixelSize: 11
                    }
                }

                Flickable {
                    id: shelfFlick
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: width
                    contentHeight: Math.max(popup.shelfContentH + 8, height)
                    interactive: popup.shelfContentH + 8 > height
                    boundsBehavior: Flickable.StopAtBounds

                    Item {
                        id: shelfContent
                        width: shelfFlick.width
                        height: popup.shelfContentH + 8

                        Repeater {
                            model: popup.shelfRows

                            delegate: Item {
                                required property int index
                                x: Look.PAD
                                y: index * Look.PITCH + Look.AREA
                                width: popup.shelfW - 2 * Look.PAD
                                height: Look.PLANK_H + 4

                                Rectangle {
                                    anchors.fill: parent
                                    height: Look.PLANK_H
                                    gradient: Gradient {
                                        orientation: Gradient.Vertical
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
                                    y: Look.PLANK_H
                                    width: parent.width
                                    height: 3
                                    color: Qt.rgba(0, 0, 0, 0.3)
                                }
                            }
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
                                width: modelData.look.w
                                height: modelData.look.h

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
                                    anchors.fill: parent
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
                                width: labelRow.implicitWidth
                                height: labelRow.implicitHeight
                                x: modelData.x
                                y: modelData.y

                                Row {
                                    id: labelRow
                                    spacing: 6

                                    Text {
                                        text: modelData.text
                                        color: systemTheme.fg_light
                                        font.family: popup.fontFamily
                                        font.pixelSize: 11
                                    }

                                    Text {
                                        text: modelData.count
                                        color: systemTheme.fg_light
                                        opacity: 0.55
                                        font.family: popup.fontFamily
                                        font.pixelSize: 11
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        const targetY = Math.max(0, modelData.row * Look.PITCH - 8);
                                        shelfScrollAnim.to = targetY;
                                        shelfScrollAnim.start();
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
                    }

                    Column {
                        anchors.centerIn: parent
                        visible: popup.placed.length === 0
                        spacing: 6

                        Text {
                            text: "No PDFs here yet"
                            color: systemTheme.fg
                            font.family: popup.fontFamily
                            font.pixelSize: 14
                        }

                        Text {
                            text: "Drop PDFs into " + popup.libraryDirShort + ": folders become shelf categories"
                            color: systemTheme.fg_light
                            font.family: popup.fontFamily
                            font.pixelSize: 11
                        }
                    }
                }

                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 24

                    Text {
                        x: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Click a spine to take it down. Arrow keys walk the shelf."
                        color: systemTheme.fg_light
                        opacity: 0.7
                        font.family: popup.fontFamily
                        font.pixelSize: 11
                    }
                }
            }

            BookOpen {
                id: bookOpen
                anchors.fill: parent
                themeObj: systemTheme
                onReadRequested: book => Quickshell.execDetached(["zathura", book.path])
                onClosed: {
                    popup.openId = "";
                    if (popup.pendingClose) {
                        popup.pendingClose = false;
                        popup.closePopup();
                    }
                }
            }
        }
    }
}
