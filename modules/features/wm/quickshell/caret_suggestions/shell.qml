import QtQuick
import Quickshell
import Quickshell.Io
import Doty.Caret

ShellRoot {
    id: root

    property var palette: ({})
    readonly property color background: palette.bg_dark || "#191b23"
    readonly property color foreground: palette.fg || "#e8e9f2"
    readonly property color accent: palette.accent || "#aabaff"

    FileView {
        id: colors
        path: (Quickshell.env("XDG_CACHE_HOME") || Quickshell.env("HOME") + "/.cache") + "/quickshell/colors.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                root.palette = JSON.parse(text());
            } catch (error) {
                root.palette = ({});
            }
        }
    }

    CaretRenderer {
        id: renderer

        content: Rectangle {
            width: 300
            height: 30
            radius: 6
            color: root.background
            border.color: root.accent
            border.width: 1

            Row {
                anchors.fill: parent
                anchors.margins: 1

                Repeater {
                    model: 3

                    delegate: Item {
                        required property int index
                        readonly property string label: renderer.view.slots?.[index] || ""
                        readonly property bool selected: renderer.view.selected === index
                        width: index === 1 ? 100 : 99
                        height: 28

                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: 2
                            color: root.accent
                            opacity: parent.selected ? 0.24 : 0
                            radius: 3
                        }

                        Rectangle {
                            visible: parent.index > 0
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            height: 14
                            width: 1
                            color: root.accent
                            opacity: 0.36
                        }

                        Text {
                            text: parent.label
                            width: parent.width - 12
                            anchors.centerIn: parent
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                            font.family: "sans-serif"
                            font.pixelSize: 13
                            font.weight: parent.index === 1 ? Font.DemiBold : Font.Normal
                            color: parent.index === 1 ? root.accent : root.foreground
                        }
                    }
                }
            }
        }
    }
}
