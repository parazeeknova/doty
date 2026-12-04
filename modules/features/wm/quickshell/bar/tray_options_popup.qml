import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import "bar_attachment" as Bar

PanelWindow {
    id: popup

    required property var themeObj
    required property string barFont
    property var targetScreen: null
    property var trayItem: null
    property real anchorPosInBar: 0
    property bool isOpen: false
    property bool isClosing: false

    readonly property int endStub: 8
    readonly property int cardWidth: 214
    readonly property int maxPopupHeight: Math.max(240, Math.floor(popup.targetScreen ? popup.targetScreen.height : 1080) - (themeObj.floatingMode ? 48 : 64))
    readonly property int menuChromeHeight: 40 + (popup.menuStack.length > 0 ? 22 : 0)
    readonly property int cardHeight: Math.min(maxPopupHeight, Math.max(54, Math.ceil(contentCol.implicitHeight) + 12))

    property real animSlideX: -cardWidth - 4
    property real animSlideY: -cardHeight - 4
    property real animProgress: 0
    property real animOpacity: 0
    property int selectedIndex: -1
    property var menuStack: []
    readonly property var currentMenu: menuStack.length > 0 ? menuStack[menuStack.length - 1] : (trayItem && trayItem.hasMenu ? trayItem.menu : null)

    signal menuClosed

    function openFor(screenObj, itemObj, posAlongBar) {
        if (!itemObj)
            return;
        if (popup.isOpen && !popup.isClosing && popup.trayItem === itemObj) {
            closePopup();
            return;
        }
        exitAnim.stop();
        popup.targetScreen = screenObj;
        popup.trayItem = itemObj;
        popup.anchorPosInBar = posAlongBar;
        popup.menuStack = [];
        popup.selectedIndex = nextValidIndex(-1, 1);
        popup.isClosing = false;
        popup.isOpen = true;
        popup.animSlideX = -popup.cardWidth - 4;
        popup.animSlideY = -popup.cardHeight - 4;
        popup.animProgress = 0;
        popup.animOpacity = 0;
        introAnim.restart();
        keyHandler.forceActiveFocus();
    }

    function closePopup() {
        if (!popup.isOpen || popup.isClosing)
            return;
        popup.isClosing = true;
        exitAnim.restart();
    }

    function nextValidIndex(current, dir) {
        var vals = menuOpener.children ? menuOpener.children.values : [];
        var next = current + dir;
        while (next >= 0 && next < vals.length) {
            if (!vals[next].isSeparator && vals[next].enabled)
                return next;
            next += dir;
        }
        return current;
    }

    function activateEntry(entry) {
        if (!entry || entry.isSeparator || !entry.enabled)
            return;
        if (entry.hasChildren) {
            var nextStack = popup.menuStack.slice();
            nextStack.push(entry);
            popup.menuStack = nextStack;
            popup.selectedIndex = -1;
            return;
        }
        entry.triggered();
        popup.closePopup();
    }

    function popMenu() {
        if (popup.menuStack.length === 0)
            return false;
        var nextStack = popup.menuStack.slice();
        nextStack.pop();
        popup.menuStack = nextStack;
        popup.selectedIndex = -1;
        return true;
    }

    screen: popup.targetScreen
    visible: popup.isOpen
    color: "transparent"
    exclusionMode: PanelWindow.ExclusionMode.Ignore
    WlrLayershell.namespace: themeObj.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.keyboardFocus: popup.isOpen ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
    focusable: true

    anchors {
        left: true
        top: true
        bottom: !themeObj.floatingMode
        right: themeObj.floatingMode
    }

    margins {
        bottom: themeObj.floatingMode ? 0 : 2
        top: themeObj.floatingMode ? 19 : 2
        left: themeObj.floatingMode ? 2 : 23
        right: themeObj.floatingMode ? 2 : 0
    }

    implicitWidth: popup.cardWidth + 24
    implicitHeight: popup.cardHeight + 24

    mask: Region {
        item: popup.isOpen ? clipViewport : null
    }

    HyprlandFocusGrab {
        active: popup.isOpen && !popup.isClosing
        windows: [popup]
        onCleared: popup.closePopup()
    }

    ParallelAnimation {
        id: introAnim

        NumberAnimation {
            target: popup
            property: "animSlideX"
            to: 0
            duration: 180
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: popup
            property: "animSlideY"
            to: 0
            duration: 180
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: popup
            property: "animProgress"
            to: 1
            duration: 220
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: popup
            property: "animOpacity"
            to: 1
            duration: 140
            easing.type: Easing.OutCubic
        }
    }

    ParallelAnimation {
        id: exitAnim

        onStopped: {
            popup.isOpen = false;
            popup.isClosing = false;
            popup.trayItem = null;
            popup.menuStack = [];
            popup.menuClosed();
        }

        NumberAnimation {
            target: popup
            property: "animSlideX"
            to: -popup.cardWidth - 4
            duration: 130
            easing.type: Easing.InCubic
        }
        NumberAnimation {
            target: popup
            property: "animSlideY"
            to: -popup.cardHeight - 4
            duration: 130
            easing.type: Easing.InCubic
        }
        NumberAnimation {
            target: popup
            property: "animProgress"
            to: 0
            duration: 140
            easing.type: Easing.InCubic
        }
        NumberAnimation {
            target: popup
            property: "animOpacity"
            to: 0
            duration: 110
            easing.type: Easing.InCubic
        }
    }

    QsMenuOpener {
        id: menuOpener
        menu: popup.currentMenu
    }

    Bar.BarAttachment {
        id: barAttachment
        screenName: popup.screen?.name ?? ""
    }

    // Full-bar seam lines extending from the attached card along the bar edge
    Rectangle {
        visible: barAttachment.expanded
        readonly property real fullLen: Math.max(0, themeObj.floatingMode ? (clipViewport.x + 1) : (clipViewport.y + 1))
        readonly property real curLen: fullLen * popup.animProgress

        x: themeObj.floatingMode ? (clipViewport.x + 1 - curLen) : 0
        y: themeObj.floatingMode ? 0 : (clipViewport.y + 1 - curLen)
        width: themeObj.floatingMode ? curLen : 1
        height: themeObj.floatingMode ? 1 : curLen
        color: themeObj.accent
        opacity: popup.animOpacity
    }

    Rectangle {
        visible: barAttachment.expanded
        readonly property real startPos: themeObj.floatingMode ? (clipViewport.x + clipViewport.width - 1) : (clipViewport.y + clipViewport.height - 1)
        readonly property real fullLen: Math.max(0, (themeObj.floatingMode ? parent.width : parent.height) - startPos)
        readonly property real curLen: fullLen * popup.animProgress

        x: themeObj.floatingMode ? startPos : 0
        y: themeObj.floatingMode ? 0 : startPos
        width: themeObj.floatingMode ? curLen : 1
        height: themeObj.floatingMode ? 1 : curLen
        color: themeObj.accent
        opacity: popup.animOpacity
    }

    Item {
        id: clipViewport

        readonly property int maxX: Math.max(8, Math.floor(popup.width - width - popup.endStub))
        readonly property int maxY: Math.max(8, Math.floor(popup.height - height - popup.endStub))

        x: themeObj.floatingMode ? Math.round(Math.max(8, Math.min(maxX, popup.anchorPosInBar - width / 2))) : 0
        y: themeObj.floatingMode ? 0 : Math.round(Math.max(8, Math.min(maxY, popup.anchorPosInBar - height / 2)))
        width: popup.cardWidth + (themeObj.floatingMode ? 0 : 1)
        height: popup.cardHeight + (themeObj.floatingMode ? 1 : 0)
        clip: true

        Rectangle {
            id: cardFrame

            x: themeObj.floatingMode ? 0 : popup.animSlideX
            y: themeObj.floatingMode ? popup.animSlideY : 0
            width: parent.width
            height: parent.height
            color: themeObj.popupBgColor
            border.width: 1
            border.color: themeObj.accent
            radius: 0
            antialiasing: false
            opacity: popup.animOpacity

            // Open seam mask on bar-touching edge
            Rectangle {
                visible: barAttachment.expanded
                x: themeObj.floatingMode ? 1 : 0
                y: themeObj.floatingMode ? 0 : 1
                width: themeObj.floatingMode ? (parent.width - 2) : 1
                height: themeObj.floatingMode ? 1 : (parent.height - 2)
                color: themeObj.popupBgColor
            }

            Item {
                id: keyHandler
                anchors.fill: parent
                focus: true

                Keys.onPressed: event => {
                    if (event.key === Qt.Key_Escape) {
                        if (!popup.popMenu())
                            popup.closePopup();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backspace) {
                        if (popup.popMenu())
                            event.accepted = true;
                    } else if (event.key === Qt.Key_Up) {
                        popup.selectedIndex = popup.nextValidIndex(popup.selectedIndex, -1);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Down) {
                        popup.selectedIndex = popup.nextValidIndex(popup.selectedIndex, 1);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Space) {
                        var vals = menuOpener.children ? menuOpener.children.values : [];
                        if (popup.selectedIndex >= 0 && popup.selectedIndex < vals.length)
                            popup.activateEntry(vals[popup.selectedIndex]);
                        event.accepted = true;
                    }
                }
            }

            Column {
                id: contentCol

                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: 6
                spacing: 4

                // Header with tray icon, title, and primary Open button if app allows activate()
                Item {
                    width: parent.width
                    height: 18

                    Row {
                        anchors.left: parent.left
                        anchors.right: openActionBtn.visible ? openActionBtn.left : parent.right
                        anchors.rightMargin: openActionBtn.visible ? 6 : 0
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 6

                        Image {
                            width: 13
                            height: 13
                            anchors.verticalCenter: parent.verticalCenter
                            source: popup.trayItem ? popup.trayItem.icon : ""
                            fillMode: Image.PreserveAspectFit
                            visible: source !== ""
                        }

                        Text {
                            width: Math.max(40, parent.width - 20)
                            anchors.verticalCenter: parent.verticalCenter
                            text: {
                                if (!popup.trayItem)
                                    return "Tray Options";
                                return String(popup.trayItem.tooltipTitle || popup.trayItem.title || popup.trayItem.id || "Tray Options");
                            }
                            color: themeObj.accent
                            font.family: popup.barFont
                            font.pixelSize: 9
                            font.bold: true
                            elide: Text.ElideRight
                            renderType: Text.NativeRendering
                        }
                    }

                    Rectangle {
                        id: openActionBtn
                        visible: !!(popup.trayItem && !popup.trayItem.onlyMenu)
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        width: openLbl.implicitWidth + 10
                        height: 16
                        color: openBtnMouse.containsMouse ? themeObj.accent : themeObj.bg_dark
                        border.width: 1
                        border.color: themeObj.accent
                        radius: 0

                        Text {
                            id: openLbl
                            anchors.centerIn: parent
                            text: "Open"
                            color: openBtnMouse.containsMouse ? themeObj.bg : themeObj.accent
                            font.family: popup.barFont
                            font.pixelSize: 7
                            font.bold: true
                            renderType: Text.NativeRendering
                        }

                        MouseArea {
                            id: openBtnMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (popup.trayItem)
                                    popup.trayItem.activate();
                                popup.closePopup();
                            }
                        }
                    }
                }

                Rectangle {
                    width: parent.width
                    height: 1
                    color: themeObj.accent
                    opacity: 0.2
                }

                // Back button when viewing a submenu
                Rectangle {
                    visible: popup.menuStack.length > 0
                    width: parent.width
                    height: 18
                    color: backMouse.containsMouse ? Qt.rgba(themeObj.accent.r, themeObj.accent.g, themeObj.accent.b, 0.18) : "transparent"

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 4
                        anchors.verticalCenter: parent.verticalCenter
                        text: " Back"
                        color: themeObj.accent
                        font.family: popup.barFont
                        font.pixelSize: 8
                        font.bold: true
                        renderType: Text.NativeRendering
                    }

                    MouseArea {
                        id: backMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: popup.popMenu()
                    }
                }

                Item {
                    width: parent.width
                    height: Math.ceil(Math.min(Math.max(120, popup.maxPopupHeight - popup.menuChromeHeight), menuListCol.implicitHeight))
                    clip: true

                    Flickable {
                        id: menuFlick
                        anchors.fill: parent
                        contentWidth: width
                        contentHeight: menuListCol.implicitHeight
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        flickableDirection: Flickable.VerticalFlick
                        interactive: contentHeight > height

                        WheelHandler {
                            enabled: menuFlick.contentHeight > menuFlick.height + 1
                            onWheel: event => {
                                var maxY = Math.max(0, menuFlick.contentHeight - menuFlick.height);
                                menuFlick.contentY = Math.max(0, Math.min(maxY, menuFlick.contentY - event.angleDelta.y * 0.6));
                                event.accepted = true;
                            }
                        }

                        Column {
                            id: menuListCol
                            width: menuFlick.contentHeight > menuFlick.height + 1 ? (parent.width - 6) : parent.width
                            spacing: 1

                            Repeater {
                                model: menuOpener.children

                                delegate: Rectangle {
                                    id: entryRow
                                    required property var modelData
                                    required property int index

                                    width: parent.width
                                    height: modelData.isSeparator ? 5 : 18
                                    color: (!modelData.isSeparator && modelData.enabled && (entryMouse.containsMouse || index === popup.selectedIndex)) ? Qt.rgba(themeObj.accent.r, themeObj.accent.g, themeObj.accent.b, 0.18) : "transparent"

                                    Rectangle {
                                        visible: modelData.isSeparator
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        height: 1
                                        color: themeObj.accent
                                        opacity: 0.16
                                    }

                                    Row {
                                        visible: !modelData.isSeparator
                                        anchors.fill: parent
                                        anchors.leftMargin: 4
                                        anchors.rightMargin: 4
                                        spacing: 6

                                        Item {
                                            width: 12
                                            height: 12
                                            anchors.verticalCenter: parent.verticalCenter

                                            Image {
                                                anchors.fill: parent
                                                source: modelData.icon
                                                visible: modelData.icon !== ""
                                                fillMode: Image.PreserveAspectFit
                                            }

                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData.checkState === Qt.Checked ? "✓" : ""
                                                color: themeObj.accent
                                                font.family: popup.barFont
                                                font.pixelSize: 8
                                                font.bold: true
                                                visible: modelData.icon === "" && (modelData.buttonType === 1 || modelData.buttonType === 2)
                                            }
                                        }

                                        Text {
                                            width: parent.width - (modelData.hasChildren ? 30 : 18)
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: String(modelData.text || "").replace(/&/g, "")
                                            color: modelData.enabled ? ((entryMouse.containsMouse || index === popup.selectedIndex) ? themeObj.accent : themeObj.fg_light) : themeObj.secondary
                                            font.family: popup.barFont
                                            font.pixelSize: 8
                                            elide: Text.ElideRight
                                            renderType: Text.NativeRendering
                                        }

                                        Text {
                                            visible: modelData.hasChildren === true
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: ""
                                            color: themeObj.accent
                                            font.family: popup.barFont
                                            font.pixelSize: 8
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    MouseArea {
                                        id: entryMouse
                                        anchors.fill: parent
                                        hoverEnabled: modelData.enabled && !modelData.isSeparator
                                        cursorShape: (modelData.enabled && !modelData.isSeparator) ? Qt.PointingHandCursor : Qt.ArrowCursor
                                        onClicked: popup.activateEntry(modelData)
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        visible: menuFlick.contentHeight > menuFlick.height + 1
                        anchors.right: parent.right
                        width: 2
                        y: menuFlick.visibleArea.yPosition * parent.height
                        height: Math.max(18, menuFlick.visibleArea.heightRatio * parent.height)
                        color: themeObj.accent
                        opacity: 0.45
                    }
                }
            }
        }
    }
}
