import QtQuick
import QtQuick.Controls.Basic as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland

PanelWindow {
    id: popup

    required property var activity
    required property var themeObj
    required property string fontFamily
    property var targetScreen: null
    property real anchorPosition: 0
    property bool opened: false
    property real reveal: 0
    signal openGallery(string screenName)

    function toggle(screen, position) {
        if (opened && targetScreen === screen) {
            closePopup();
            return;
        }
        targetScreen = screen;
        anchorPosition = position;
        opened = true;
        reveal = 1;
        content.forceActiveFocus();
    }

    function closePopup() {
        opened = false;
        reveal = 0;
    }

    function bytes(value) {
        if (value >= 1048576)
            return (value / 1048576).toFixed(1) + " MB";
        if (value >= 1024)
            return Math.floor(value / 1024) + " KB";
        return value + " B";
    }

    Connections {
        target: popup.activity
        function onCountChanged() {
            if (popup.activity.count === 0)
                popup.closePopup();
        }
    }

    Behavior on reveal {
        NumberAnimation {
            duration: 165
            easing.type: Easing.OutCubic
        }
    }

    screen: targetScreen
    visible: targetScreen !== null && (opened || reveal > 0)
    color: "transparent"
    implicitWidth: 315
    implicitHeight: Math.min(410, Math.max(118, (activity.entries.count * 58) + (activity.downloads && activity.queue ? 104 : 81)))
    exclusionMode: PanelWindow.ExclusionMode.Ignore
    WlrLayershell.namespace: themeObj.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.keyboardFocus: opened ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
    focusable: true

    anchors {
        left: true
        top: true
    }

    margins {
        left: themeObj.floatingMode ? Math.max(3, Math.min(anchorPosition - popup.implicitWidth / 2, (popup.targetScreen?.width ?? 1920) - popup.implicitWidth - 3)) : 24
        top: themeObj.floatingMode ? 23 : Math.max(3, Math.min(anchorPosition - 24, (popup.targetScreen?.height ?? 1080) - popup.implicitHeight - 3))
    }

    HyprlandFocusGrab {
        active: popup.opened
        windows: [popup]
        onCleared: popup.closePopup()
    }

    Rectangle {
        id: content
        anchors.fill: parent
        focus: true
        Keys.onEscapePressed: popup.closePopup()
        color: popup.themeObj.bg
        border.color: Qt.alpha(popup.themeObj.accent, 0.42)
        radius: 8
        clip: true
        opacity: popup.reveal
        transform: Translate {
            x: popup.themeObj.floatingMode ? 0 : (popup.reveal - 1) * 12
            y: popup.themeObj.floatingMode ? (popup.reveal - 1) * 12 : 0
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 10
            spacing: 6

            RowLayout {
                Layout.fillWidth: true

                Text {
                    Layout.fillWidth: true
                    text: "Stash activity"
                    color: popup.themeObj.fg
                    font.family: popup.fontFamily
                    font.bold: true
                    font.pixelSize: 12
                }

                Controls.ToolButton {
                    text: "󰋩"
                    font.family: popup.fontFamily
                    font.pixelSize: 16
                    implicitWidth: 28
                    implicitHeight: 25
                    palette.buttonText: popup.themeObj.accent
                    background: Rectangle {
                        radius: 4
                        color: parent.hovered ? Qt.alpha(popup.themeObj.accent, 0.18) : "transparent"
                    }
                    Controls.ToolTip.visible: hovered
                    Controls.ToolTip.text: "Open Stash gallery"
                    onClicked: {
                        popup.openGallery(popup.targetScreen.name);
                        popup.closePopup();
                    }
                }
            }

            ListView {
                id: list
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 4
                boundsBehavior: Flickable.StopAtBounds
                model: popup.activity.entries
                Controls.ScrollBar.vertical: Controls.ScrollBar {}
                section.property: "sectionName"
                section.delegate: Text {
                    required property string section
                    width: list.width
                    height: 23
                    verticalAlignment: Text.AlignVCenter
                    text: section + " · " + (section === "Downloads" ? popup.activity.downloads : popup.activity.queue)
                    color: popup.themeObj.accent
                    font.family: popup.fontFamily
                    font.pixelSize: 10
                }

                delegate: Rectangle {
                    id: row
                    required property string label
                    required property string stage
                    required property string sectionName
                    required property string thumbnail
                    required property double received
                    required property double total
                    readonly property bool downloading: sectionName === "Downloads"

                    width: list.width - 8
                    height: 54
                    radius: 5
                    color: popup.themeObj.bg_dark

                    RowLayout {
                        anchors.fill: parent
                        anchors.margins: 5
                        spacing: 8

                        Rectangle {
                            Layout.preferredWidth: 44
                            Layout.fillHeight: true
                            radius: 4
                            color: popup.themeObj.bg
                            clip: true

                            Text {
                                anchors.centerIn: parent
                                visible: preview.status !== Image.Ready
                                text: row.downloading ? "󰇚" : "󰋩"
                                color: popup.themeObj.accent
                                font.family: popup.fontFamily
                                font.pixelSize: 16
                            }

                            Image {
                                id: preview
                                anchors.fill: parent
                                asynchronous: true
                                source: row.thumbnail ? "file://" + row.thumbnail.split("/").map(encodeURIComponent).join("/") : ""
                                sourceSize: Qt.size(128, 128)
                                fillMode: Image.PreserveAspectCrop
                                opacity: status === Image.Ready ? 1 : 0
                                Behavior on opacity {
                                    NumberAnimation {
                                        duration: 150
                                    }
                                }
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 3

                            Text {
                                Layout.fillWidth: true
                                text: row.label
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: popup.themeObj.fg
                                font.family: popup.fontFamily
                                font.pixelSize: 10
                            }

                            Text {
                                Layout.fillWidth: true
                                text: row.downloading && row.received > 0 ? popup.bytes(row.received) + (row.total > 0 ? " / " + popup.bytes(row.total) : " downloaded") : row.stage
                                elide: Text.ElideRight
                                color: popup.themeObj.fg_light
                                font.family: popup.fontFamily
                                font.pixelSize: 9
                            }

                            Controls.ProgressBar {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 3
                                visible: row.downloading
                                value: row.total > 0 ? Math.min(1, row.received / row.total) : 0
                                indeterminate: row.total <= 0
                                palette.highlight: popup.themeObj.accent
                            }
                        }
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: popup.activity.count > popup.activity.entries.count
                text: "+" + (popup.activity.count - popup.activity.entries.count) + " more"
                color: popup.themeObj.fg_light
                font.family: popup.fontFamily
                font.pixelSize: 9
            }
        }
    }
}
