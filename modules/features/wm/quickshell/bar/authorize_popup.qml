import QtQuick
import QtQuick.Controls
import QtQuick.Window
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

PanelWindow {
    id: popup

    required property var themeObj
    required property string barFont
    property var targetScreen: null
    property string socketPath: ""
    property string action: ""
    property bool submitted: false
    property bool checking: false
    readonly property bool isOpen: socketPath !== ""

    function acceptsPath(path) {
        const runtime = Quickshell.env("XDG_RUNTIME_DIR") + "/";
        return path.startsWith(runtime) && /^apos-auth\.[a-zA-Z0-9]{10}\/password$/.test(path.slice(runtime.length));
    }

    function open(screen, path, mode) {
        targetScreen = screen;
        action = mode === "switch" ? "rebuild" : "update";
        socketPath = path;
        passwordSocket.connected = true;
    }

    function closePrompt() {
        password.clear();
        submitted = false;
        checking = false;
        socketPath = "";
        passwordSocket.connected = false;
    }

    function confirm() {
        if (!passwordSocket.connected || checking || !password.length)
            return;
        const marker = submitted ? "" : "1";
        checking = true;
        submitted = true;
        passwordSocket.write(marker + password.text + "\n");
        passwordSocket.flush();
        password.clear();
    }

    Socket {
        id: passwordSocket
        path: popup.socketPath
        parser: SplitParser {
            onRead: message => {
                if (message === "retry") {
                    popup.checking = false;
                    password.forceActiveFocus();
                } else if (message === "done") {
                    popup.closePrompt();
                }
            }
        }
        onConnectedChanged: {
            if (connected)
                password.forceActiveFocus();
            else
                popup.closePrompt();
        }
        onError: popup.closePrompt()
    }

    screen: targetScreen
    visible: isOpen && targetScreen !== null
    onBackingWindowVisibleChanged: {
        if (backingWindowVisible)
            password.forceActiveFocus();
    }
    color: "transparent"
    readonly property bool floating: themeObj.floatingMode
    implicitWidth: 271
    implicitHeight: 37
    exclusionMode: PanelWindow.ExclusionMode.Ignore
    WlrLayershell.namespace: themeObj.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: visible ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    anchors {
        left: true
        top: true
        right: popup.floating
        bottom: !popup.floating
    }

    margins {
        left: popup.floating ? 2 : 23
        top: popup.floating ? 19 : 2
        right: popup.floating ? 2 : 0
        bottom: popup.floating ? 0 : 2
    }

    mask: Region {
        item: viewport
    }

    Bar.BarAttachment {
        id: barAttachment
        screenName: popup.targetScreen?.name ?? ""
    }

    Repeater {
        model: barAttachment.expanded ? 2 : 0

        Rectangle {
            required property int index
            readonly property real start: popup.floating ? viewport.x : viewport.y
            readonly property real end: start + (popup.floating ? viewport.width : viewport.height) - 1
            readonly property real span: index === 0 ? start + 1 : (popup.floating ? popup.width : popup.height) - end

            x: popup.floating && index === 1 ? end : 0
            y: !popup.floating && index === 1 ? end : 0
            width: popup.floating ? span : 1
            height: popup.floating ? 1 : span
            color: popup.themeObj.accent
        }
    }

    HyprlandFocusGrab {
        active: popup.visible
        windows: [popup]
        onCleared: popup.closePrompt()
    }

    Item {
        id: viewport
        x: popup.floating ? Math.round((popup.width - width) / 2) : 1
        y: popup.floating ? 1 : Math.round((popup.height - height) / 2)
        width: 270
        height: 36
        clip: true

        Rectangle {
            anchors.fill: parent
            anchors.leftMargin: !popup.floating && barAttachment.expanded ? -1 : 0
            anchors.topMargin: popup.floating && barAttachment.expanded ? -1 : 0
            color: popup.themeObj.popupBgColor
            border.color: popup.themeObj.accent

            TextField {
                id: password
                anchors.fill: parent
                anchors.margins: 6
                leftPadding: 25
                rightPadding: 6
                placeholderText: popup.checking ? "Checking password…" : popup.submitted ? "Incorrect password. Try again." : "Password to " + popup.action + " system"
                readOnly: popup.checking
                placeholderTextColor: popup.themeObj.secondary
                color: popup.themeObj.fg
                font.family: popup.barFont
                font.pixelSize: 10
                focus: true
                Window.onActiveChanged: {
                    if (Window.active && popup.isOpen)
                        forceActiveFocus();
                }
                echoMode: TextInput.Password
                inputMethodHints: Qt.ImhHiddenText | Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                maximumLength: 1024
                validator: RegularExpressionValidator {
                    regularExpression: /[^\r\n\x00]*/
                }
                selectByMouse: false
                Accessible.name: placeholderText
                onAccepted: popup.confirm()
                Keys.onEscapePressed: popup.closePrompt()

                background: null

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 7
                    anchors.verticalCenter: parent.verticalCenter
                    text: ""
                    color: popup.themeObj.accent
                    font.family: popup.barFont
                    font.pixelSize: 11
                }
            }
        }
    }
}
