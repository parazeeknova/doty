import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Window
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: popup

    required property string ipcTarget
    required property Component panelContent
    property bool holdWhileClosing: false
    property bool centerVertical: false
    readonly property bool keyboardLaunch: Quickshell.env("QS_KEYBOARD") === "1"
    readonly property string monitorName: Hyprland.focusedMonitor?.name ?? ""
    signal closeRequested
    signal pageRequested(string page)

    IpcHandler {
        target: popup.ipcTarget
        function close() {
            popup.closeRequested();
        }

        function openPage(page: string): void {
            popup.pageRequested(page);
        }
    }

    Variants {
        model: {
            const screens = Quickshell.screens;
            const active = screens.find(screen => screen.name === popup.monitorName);
            return active ? [active] : screens.slice(0, 1);
        }

        delegate: PanelWindow {
            id: win

            required property var modelData
            readonly property bool floating: Colors.floatingMode
            readonly property int stub: 8
            readonly property int cardWidth: Math.min(240, modelData.width - 40)
            readonly property int cardHeight: Math.min(page.implicitHeight + 18, modelData.height - (win.floating ? 36 : 46))
            property real slide: 1
            property bool closing: false
            property bool primeFocus: popup.keyboardLaunch

            screen: modelData
            color: "transparent"
            exclusionMode: PanelWindow.ExclusionMode.Ignore
            implicitWidth: cardWidth + 1
            implicitHeight: floating ? cardHeight + 1 : cardHeight + 2 * stub
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.namespace: floating ? "quickshell-attached-top" : "quickshell-attached"
            WlrLayershell.keyboardFocus: primeFocus ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.OnDemand
            mask: Region {
                item: viewport
            }

            anchors {
                left: true
                top: true
                bottom: !win.floating
                right: win.floating
            }

            margins {
                bottom: win.floating ? 0 : 2
                top: win.floating ? 19 : 2
                left: win.floating ? 2 : 23
                right: win.floating ? 2 : 0
            }

            Component.onCompleted: enter.start()

            Timer {
                interval: 75
                running: win.primeFocus
                onTriggered: win.primeFocus = false
            }

            Connections {
                target: popup
                function onHoldWhileClosingChanged() {
                    if (!popup.holdWhileClosing && win.closing && !leave.running)
                        Qt.quit();
                }
                function onCloseRequested() {
                    if (win.closing)
                        return;
                    win.closing = true;
                    enter.stop();
                    leave.start();
                }
            }

            NumberAnimation {
                id: enter
                target: win
                property: "slide"
                to: 0
                duration: 180
                easing.type: Easing.OutCubic
            }

            NumberAnimation {
                id: leave
                target: win
                property: "slide"
                to: 1
                duration: 140
                easing.type: Easing.InCubic
                onFinished: {
                    if (!popup.holdWhileClosing)
                        Qt.quit();
                }
            }

            HyprlandFocusGrab {
                active: !win.closing
                windows: [win]
                onCleared: popup.closeRequested()
            }

            Bar.BarAttachment {
                id: barAttachment
                screenName: win.modelData.name
            }

            Repeater {
                model: barAttachment.expanded ? 2 : 0

                Rectangle {
                    required property int index
                    readonly property real start: win.floating ? viewport.x : viewport.y
                    readonly property real end: start + (win.floating ? viewport.width : viewport.height) - 1
                    readonly property real extent: win.floating ? win.width : win.height
                    readonly property real length: Math.max(0, index === 0 ? start + 1 : extent - end) * (1 - win.slide)
                    readonly property real offset: index === 0 ? start + 1 - length : end

                    x: win.floating ? offset : 0
                    y: win.floating ? 0 : offset
                    width: win.floating ? length : 1
                    height: win.floating ? 1 : length
                    color: Colors.accent
                    opacity: 1 - win.slide
                }
            }

            Item {
                id: viewport
                x: win.floating ? parent.width - win.cardWidth - win.stub : 1
                y: win.floating ? 1 : (popup.centerVertical ? Math.round((parent.height - win.cardHeight) / 2) : parent.height - win.cardHeight - win.stub)
                width: win.cardWidth
                height: win.cardHeight
                clip: true

                Rectangle {
                    readonly property int overlap: barAttachment.expanded ? 1 : 0
                    width: parent.width + (win.floating ? 0 : overlap)
                    height: parent.height + (win.floating ? overlap : 0)
                    x: win.floating ? 0 : -overlap - win.slide * width
                    y: win.floating ? -overlap - win.slide * height : 0
                    opacity: 1 - win.slide
                    color: Colors.popupBgColor
                    border.color: Colors.accent

                    FocusScope {
                        id: navigation
                        anchors.fill: parent
                        focus: true

                        readonly property Item focused: Window.activeFocusItem
                        onFocusedChanged: {
                            if (!focused || focused === navigation)
                                return;
                            const y = focused.mapToItem(scroll.contentItem, 0, 0).y;
                            if (y < scroll.contentY)
                                scroll.contentY = Math.max(0, y - 6);
                            else if (y + focused.height > scroll.contentY + scroll.height)
                                scroll.contentY = Math.max(0, Math.min(scroll.contentHeight - scroll.height, y + focused.height - scroll.height + 6));
                        }

                        function step(forward: bool) {
                            const start = focused ?? navigation;
                            let item = start.nextItemInFocusChain(forward);
                            const first = item;
                            while (item && item !== start) {
                                if (item.enabled && item.visible && item.activeFocusOnTab) {
                                    item.forceActiveFocus(forward ? Qt.TabFocusReason : Qt.BacktabFocusReason);
                                    return;
                                }
                                item = item.nextItemInFocusChain(forward);
                                if (item === first)
                                    return;
                            }
                        }

                        Keys.onEscapePressed: popup.closeRequested()
                        Keys.onUpPressed: navigation.step(false)
                        Keys.onDownPressed: navigation.step(true)

                        Flickable {
                            id: scroll
                            anchors.fill: parent
                            anchors.margins: 1
                            clip: true
                            contentWidth: width
                            contentHeight: page.implicitHeight + 16
                            flickableDirection: Flickable.VerticalFlick
                            boundsBehavior: Flickable.StopAtBounds

                            WheelHandler {
                                enabled: scroll.contentHeight > scroll.height + 1
                                onWheel: event => {
                                    var maxY = Math.max(0, scroll.contentHeight - scroll.height);
                                    scroll.contentY = Math.max(0, Math.min(maxY, scroll.contentY - event.angleDelta.y * 0.6));
                                    event.accepted = true;
                                }
                            }

                            ScrollBar.vertical: ScrollBar {
                                policy: scroll.contentHeight > scroll.height + 1 ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                                padding: 1
                                contentItem: Rectangle {
                                    implicitWidth: 2
                                    color: Colors.accent
                                    opacity: 0.45
                                }
                            }

                            Loader {
                                id: page
                                x: 8
                                y: 8
                                width: scroll.width - 16
                                sourceComponent: popup.panelContent
                                focus: true
                                onLoaded: {
                                    if (popup.keyboardLaunch)
                                        navigation.step(true);
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
