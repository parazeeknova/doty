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
    // State properties
    property string searchQuery: ""
    property var emojisDb: []
    property var filteredEmojis: []
    property int selectedIndex: 0
    // Theme tokens (Gruvbox Material Dark)
    readonly property color colorBgDark: "#e61d2021"
    // Sleek dark background
    readonly property color colorBgCell: theme.bg_dark
    // Item cell bg
    readonly property color colorBgActive: "#504945"
    // Selected cell bg
    readonly property color colorBorder: theme.accent
    // Accent border
    readonly property color colorText: theme.accent
    // Foreground text
    readonly property color colorTextMuted: "#a89984"
    // Muted text
    readonly property color colorHover: "#665c54"
    // Hover cell bg
    readonly property string fontName: "FiraCode Nerd Font"

    signal requestClose

    function filterEmojis() {
        var temp = [];
        var query = searchQuery.trim().toLowerCase();
        for (var i = 0; i < emojisDb.length; i++) {
            var item = emojisDb[i];
            if (query === "") {
                temp.push(item);
            } else {
                if (item.name.indexOf(query) !== -1 || item.char.indexOf(query) !== -1)
                    temp.push(item);
            }
        }
        filteredEmojis = temp;
        selectedIndex = 0;
    }

    onSearchQueryChanged: filterEmojis()

    Theme {
        id: theme
    }

    // Process to run the compiled Rust helper to get emojis JSON
    Process {
        id: getEmojisProc

        command: [root.homeDir + "/.config/quickshell/emoji_popup/get_emojis"]
        running: true

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.emojisDb = JSON.parse(this.text);
                    root.filterEmojis();
                } catch (e) {
                    console.log("Failed to parse emojis JSON: " + e);
                }
            }
        }
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        target: "emoji_popup"
    }

    // Copy selected emoji process
    Process {
        id: copyProc

        property string emojiChar: ""

        command: ["sh", "-c", "echo -n \"$1\" | wl-copy && notify-send -t 1000 -h string:x-canonical-private-synchronous:emoji-notify -a \"emoji picker\" -i \"edit-copy\" \"copied to clipboard\" \"$1\"", "sh", emojiChar]
        running: false
        onExited: {
            root.requestClose();
        }
    }

    // Render Window on each Screen
    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: 200
                readonly property int cardHeight: 260
                property real animSlideX: -200
                property real animSlideY: -280
                property real animProgress: 0
                property real animOpacity: 0

                function closePopup() {
                    if (isClosing)
                        return;

                    isClosing = true;
                    exitAnim.start();
                }

                screen: modelData
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top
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

                    // Main Container
                    Rectangle {
                        x: theme.floatingMode ? 0 : (win.animSlideX - (barAttachment.expanded ? 1 : 0))
                        y: theme.floatingMode ? (win.animSlideY - (barAttachment.expanded ? 1 : 0)) : 0
                        width: parent.width + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        height: parent.height + (theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        opacity: win.animOpacity
                        color: theme.popupBgColor // transparent matching other widgets
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        focus: true
                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                win.closePopup();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Left) {
                                if (root.selectedIndex > 0)
                                    root.selectedIndex--;

                                event.accepted = true;
                            } else if (event.key === Qt.Key_Right) {
                                if (root.selectedIndex < root.filteredEmojis.length - 1)
                                    root.selectedIndex++;

                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up) {
                                if (root.selectedIndex >= 5)
                                    root.selectedIndex -= 5;

                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down) {
                                if (root.selectedIndex + 5 < root.filteredEmojis.length)
                                    root.selectedIndex += 5;

                                event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                if (root.filteredEmojis.length > 0) {
                                    copyProc.emojiChar = root.filteredEmojis[root.selectedIndex].char;
                                    copyProc.running = true;
                                }
                                event.accepted = true;
                            }
                        }

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 4
                            spacing: 4

                            // Search Field (Underline only, matching rofi inputbar)
                            Rectangle {
                                Layout.fillWidth: true
                                height: 16
                                color: "transparent"

                                TextInput {
                                    id: searchInput

                                    anchors.fill: parent
                                    anchors.bottomMargin: 2
                                    verticalAlignment: TextInput.AlignVCenter
                                    color: theme.fg
                                    font.family: root.fontName
                                    font.pixelSize: 8
                                    focus: true
                                    onTextChanged: {
                                        root.searchQuery = text.toLowerCase();
                                    }

                                    Text {
                                        text: "search..."
                                        color: theme.secondary
                                        font.family: root.fontName
                                        font.pixelSize: 8
                                        visible: searchInput.text === ""
                                        anchors.fill: parent
                                        verticalAlignment: Text.AlignVCenter
                                    }
                                }

                                // Underline
                                Rectangle {
                                    anchors.bottom: parent.bottom
                                    width: parent.width
                                    height: 1
                                    color: searchInput.activeFocus ? theme.fg : theme.secondary
                                }
                            }

                            // Grid of Emojis
                            GridView {
                                id: gridView

                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                clip: true
                                cellWidth: gridView.width / 5
                                cellHeight: 32
                                model: root.filteredEmojis

                                delegate: Rectangle {
                                    width: gridView.cellWidth - 2
                                    height: gridView.cellHeight - 2
                                    color: (root.selectedIndex === index) ? theme.bg_dark : "transparent"
                                    radius: 0

                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.char
                                        font.family: root.fontName
                                        font.pixelSize: 14
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        onEntered: {
                                            root.selectedIndex = index;
                                        }
                                        onClicked: {
                                            copyProc.emojiChar = modelData.char;
                                            copyProc.running = true;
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
