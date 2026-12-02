import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root

    readonly property string directory: Quickshell.env("WABI_MEDIA_PICKER")
    property var tiles: []
    Theme {
        id: theme
    }

    function choose(index) {
        if (index < 0 || index >= tiles.length)
            return;
        choice.setText(String(index));
        Qt.quit();
    }

    Component.onCompleted: {
        if (!directory)
            Qt.quit();
    }

    FileView {
        path: root.directory + "/tiles.json"
        onLoaded: {
            root.tiles = JSON.parse(text());
            grid.currentIndex = root.tiles.length > 0 ? 0 : -1;
            grid.forceActiveFocus();
        }
        onLoadFailed: Qt.quit()
    }

    FileView {
        id: choice
        path: root.directory + "/choice"
        blockWrites: true
        printErrors: false
    }

    PanelWindow {
        id: window
        color: theme.bg_dark
        implicitWidth: Math.min(780, screen ? screen.width - 48 : 780)
        implicitHeight: Math.min(530, screen ? screen.height - 48 : 530)
        WlrLayershell.namespace: "wabi-media-picker"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        focusable: true
        exclusionMode: PanelWindow.ExclusionMode.Ignore

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 14
            spacing: 10

            RowLayout {
                Layout.fillWidth: true

                Text {
                    text: "Images and videos"
                    color: theme.fg
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 16
                    Layout.fillWidth: true
                }

                Button {
                    text: "Close"
                    font.family: "FiraCode Nerd Font"
                    onClicked: Qt.quit()
                }
            }

            GridView {
                id: grid
                Layout.fillWidth: true
                Layout.fillHeight: true
                focus: true
                clip: true
                activeFocusOnTab: true
                cellWidth: width / Math.max(1, Math.floor(width / 175))
                cellHeight: 139
                cacheBuffer: cellHeight
                model: root.tiles

                Keys.onPressed: function (event) {
                    if (event.key === Qt.Key_Escape) {
                        Qt.quit();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        root.choose(grid.currentIndex);
                        event.accepted = true;
                    }
                }

                delegate: Item {
                    id: tile
                    required property var modelData
                    required property int index
                    width: grid.cellWidth
                    height: grid.cellHeight

                    readonly property string thumb: root.directory + "/thumb-" + index + ".png"
                    Component.onCompleted: thumbnail.running = true

                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 4
                        color: theme.bg_light
                        border.color: grid.currentIndex === tile.index ? theme.accent : "#504945"

                        Image {
                            id: image
                            anchors.fill: parent
                            anchors.margins: 3
                            anchors.bottomMargin: 24
                            cache: false
                            asynchronous: true
                            fillMode: Image.PreserveAspectFit
                        }

                        Text {
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: 5
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.margins: 6
                            elide: Text.ElideMiddle
                            text: tile.modelData.name
                            color: theme.fg
                            font.family: "FiraCode Nerd Font"
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            onEntered: grid.currentIndex = tile.index
                            onClicked: root.choose(tile.index)
                        }
                    }

                    Process {
                        id: thumbnail
                        command: ["wabi-desktop", "menu", "thumbnail", tile.modelData.path, tile.thumb]
                        onExited: function (code) {
                            if (code === 0)
                                image.source = "file://" + tile.thumb;
                        }
                    }
                }
            }
        }
    }
}
