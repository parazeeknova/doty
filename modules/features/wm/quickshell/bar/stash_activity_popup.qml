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
    required property bool barExpanded
    property var targetScreen: null
    readonly property bool floating: themeObj.floatingMode
    readonly property int cardWidth: 240
    readonly property int maxCardHeight: Math.min(360, (targetScreen?.height ?? 1080) - (floating ? 20 : 4))
    readonly property int sectionCount: (activity.downloads > 0 ? 1 : 0) + (activity.queue > 0 ? 1 : 0)
    readonly property int rowHeight: 54
    readonly property int sectionHeight: 23
    readonly property int cardHeight: Math.min(maxCardHeight, Math.max(118, 42 + activity.entries.count * (rowHeight + 4) + sectionCount * sectionHeight + (activity.count > activity.entries.count ? 16 : 0)))
    property bool opened: false
    property real reveal: 0
    signal openGallery(string screenName)

    function toggle(screen) {
        if (opened && targetScreen === screen) {
            closePopup();
            return;
        }
        targetScreen = screen;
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
    implicitWidth: cardWidth + 1
    implicitHeight: floating ? cardHeight + 1 : cardHeight + 16
    exclusionMode: PanelWindow.ExclusionMode.Ignore
    WlrLayershell.namespace: themeObj.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.keyboardFocus: opened ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
    focusable: true

    anchors {
        left: true
        top: true
        bottom: !popup.floating
        right: popup.floating
    }

    margins {
        top: popup.floating ? 19 : 2
        bottom: popup.floating ? 0 : 2
        left: popup.floating ? 2 : 23
        right: popup.floating ? 2 : 0
    }

    mask: Region {
        item: cardViewport
    }

    HyprlandFocusGrab {
        active: popup.opened
        windows: [popup]
        onCleared: popup.closePopup()
    }

    Rectangle {
        visible: popup.barExpanded
        readonly property real end: popup.floating ? cardViewport.x + 1 : cardViewport.y + 1
        readonly property real length: Math.max(0, end) * popup.reveal
        x: popup.floating ? end - length : 0
        y: popup.floating ? 0 : end - length
        width: popup.floating ? length : 1
        height: popup.floating ? 1 : length
        color: popup.themeObj.accent
        opacity: popup.reveal
    }

    Rectangle {
        visible: popup.barExpanded
        readonly property real start: popup.floating ? cardViewport.x + cardViewport.width - 1 : cardViewport.y + cardViewport.height - 1
        readonly property real length: Math.max(0, (popup.floating ? parent.width : parent.height) - start) * popup.reveal
        x: popup.floating ? start : 0
        y: popup.floating ? 0 : start
        width: popup.floating ? length : 1
        height: popup.floating ? 1 : length
        color: popup.themeObj.accent
        opacity: popup.reveal
    }

    Item {
        id: cardViewport
        x: popup.floating ? Math.round((parent.width - popup.cardWidth) / 2) : 1
        y: popup.floating ? 1 : Math.round((parent.height - popup.cardHeight) / 2)
        width: popup.cardWidth
        height: popup.cardHeight
        clip: true

        Rectangle {
            id: content
            width: parent.width + (!popup.floating && popup.barExpanded ? 1 : 0)
            height: parent.height + (popup.floating && popup.barExpanded ? 1 : 0)
            x: popup.floating ? 0 : (popup.reveal - 1) * parent.width - (popup.barExpanded ? 1 : 0)
            y: popup.floating ? (popup.reveal - 1) * parent.height - (popup.barExpanded ? 1 : 0) : 0
            focus: true
            Keys.onEscapePressed: popup.closePopup()
            color: popup.themeObj.popupBgColor
            border.width: 1
            border.color: popup.themeObj.accent
            radius: 0
            antialiasing: false
            clip: true
            opacity: popup.reveal

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 10
                spacing: 4

                RowLayout {
                    Layout.fillWidth: true

                    Text {
                        Layout.fillWidth: true
                        text: "Stash"
                        color: popup.themeObj.accent
                        font.family: popup.fontFamily
                        font.bold: true
                        font.pixelSize: 10
                    }

                    Controls.ToolButton {
                        id: galleryButton
                        text: "󰋩"
                        font.family: popup.fontFamily
                        font.pixelSize: 14
                        implicitWidth: 20
                        implicitHeight: 18
                        padding: 0
                        contentItem: Text {
                            text: galleryButton.text
                            font: galleryButton.font
                            color: popup.themeObj.accent
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                        }
                        background: Rectangle {
                            color: parent.hovered ? Qt.alpha(popup.themeObj.accent, 0.18) : "transparent"
                        }
                        Controls.ToolTip {
                            visible: galleryButton.hovered
                            delay: 500
                            contentItem: Text {
                                text: "Open gallery"
                                color: popup.themeObj.accent
                                font.family: popup.fontFamily
                                font.pixelSize: 9
                            }
                            background: Rectangle {
                                color: popup.themeObj.bg
                                border.color: popup.themeObj.accent
                            }
                        }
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
                    section.property: "sectionName"
                    section.delegate: Text {
                        required property string section
                        width: list.width
                        height: popup.sectionHeight
                        verticalAlignment: Text.AlignVCenter
                        text: section === "Downloads" ? "Downloads · " + popup.activity.downloads : "Queue · " + popup.activity.queue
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

                        width: list.width
                        height: popup.rowHeight
                        color: popup.themeObj.bg_dark

                        RowLayout {
                            anchors.fill: parent
                            anchors.margins: 5
                            spacing: 8

                            Rectangle {
                                Layout.preferredWidth: 44
                                Layout.fillHeight: true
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
                                    color: popup.themeObj.accent
                                    font.family: popup.fontFamily
                                    font.pixelSize: 10
                                }

                                Text {
                                    Layout.fillWidth: true
                                    text: row.downloading && row.received > 0 ? popup.bytes(row.received) + (row.total > 0 ? " / " + popup.bytes(row.total) : " downloaded") : row.stage
                                    elide: Text.ElideRight
                                    color: popup.themeObj.accent
                                    opacity: 0.8
                                    font.family: popup.fontFamily
                                    font.pixelSize: 9
                                }

                                Rectangle {
                                    id: progress
                                    readonly property bool indeterminate: row.total <= 0
                                    readonly property real fraction: indeterminate ? 0 : Math.min(1, row.received / row.total)
                                    property real sweep: 0

                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 4
                                    visible: row.downloading
                                    clip: true
                                    color: Qt.alpha(popup.themeObj.accent, 0.24)

                                    Rectangle {
                                        x: progress.indeterminate ? (progress.width + width) * progress.sweep - width : 0
                                        width: progress.width * (progress.indeterminate ? 0.3 : progress.fraction)
                                        height: parent.height
                                        color: popup.themeObj.accent

                                        Behavior on width {
                                            enabled: !progress.indeterminate
                                            NumberAnimation {
                                                duration: 240
                                                easing.type: Easing.OutCubic
                                            }
                                        }
                                    }

                                    NumberAnimation on sweep {
                                        running: popup.opened && progress.visible && progress.indeterminate
                                        loops: Animation.Infinite
                                        from: 0
                                        to: 1
                                        duration: 1050
                                        easing.type: Easing.InOutSine
                                    }
                                }
                            }
                        }
                    }
                }

                Text {
                    Layout.fillWidth: true
                    visible: popup.activity.count > popup.activity.entries.count
                    text: "+" + (popup.activity.count - popup.activity.entries.count) + " more"
                    color: popup.themeObj.accent
                    font.family: popup.fontFamily
                    font.pixelSize: 9
                }
            }
        }
    }
}
