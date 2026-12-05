import QtQuick
import Quickshell
import Quickshell.Io
import Doty.Caret

ShellRoot {
    id: root

    property var palette: ({})
    readonly property color background: palette.bg_dark || "#191b23"
    readonly property color surface: palette.bg_light || "#2b3040"
    readonly property color foreground: palette.fg || "#e8e9f2"
    readonly property color accent: palette.accent || "#aabaff"

    FileView {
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
            id: bar

            width: renderer.view.width || 0
            height: renderer.view.height || 0
            color: root.background
            border.color: root.accent
            border.width: 1

            Repeater {
                model: 3

                delegate: Item {
                    id: cell

                    required property int index
                    readonly property bool center: index === 1
                    readonly property string label: renderer.view.slots?.[index] || ""
                    readonly property bool selected: renderer.view.selected === index

                    x: Math.max(1, index * bar.width / 3)
                    y: 1
                    width: bar.width / 3 - (index === 1 ? 0 : 1)
                    height: bar.height - 2

                    Rectangle {
                        anchors.fill: parent
                        color: cell.selected ? root.accent : root.surface
                        visible: cell.selected || cell.center
                    }

                    Text {
                        text: cell.label || (cell.center ? "—" : "")
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        width: parent.width - 8
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                        font.family: "FiraCode Nerd Font"
                        font.pixelSize: 12
                        font.weight: cell.center ? Font.DemiBold : Font.Normal
                        color: cell.selected ? root.background : cell.center && cell.label ? root.accent : root.foreground
                        opacity: cell.label ? 1 : 0.65
                    }
                }
            }
        }
    }
}
