import QtQuick
import Quickshell
import Quickshell.Io
import Doty.Caret

ShellRoot {
    id: root

    property var palette: ({})
    property bool glassEnabled: false
    readonly property color background: palette.bg_dark || "#191b23"
    readonly property color surface: palette.bg_light || "#2b3040"
    readonly property color foreground: palette.fg || "#e8e9f2"
    readonly property color accent: palette.accent || "#aabaff"
    onPaletteChanged: renderer.requestRepaint()
    onGlassEnabledChanged: renderer.requestRepaint()

    component LabelMetrics: TextMetrics {
        required property int slot
        readonly property int cellWidth: Math.max(32, Math.ceil(Math.max(advanceWidth, boundingRect.width)) + 16)

        text: renderer.view.slots?.[slot] || ""
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 11
        font.weight: slot === 1 ? Font.DemiBold : Font.Normal
    }

    LabelMetrics {
        id: leftMetrics
        slot: 0
    }
    LabelMetrics {
        id: centerMetrics
        slot: 1
    }
    LabelMetrics {
        id: rightMetrics
        slot: 2
    }

    FileView {
        path: Quickshell.env("HOME") + "/.cache/quickshell/glass_state"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.glassEnabled = text().trim() === "true"
    }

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

            readonly property list<int> slotWidths: [leftMetrics.cellWidth, centerMetrics.cellWidth, rightMetrics.cellWidth]

            width: leftMetrics.cellWidth + centerMetrics.cellWidth + rightMetrics.cellWidth
            height: renderer.view.height || 0
            color: root.glassEnabled ? Qt.alpha(root.background, 0.80) : root.background
            border.color: root.accent
            border.width: 1

            Repeater {
                model: 3

                delegate: Item {
                    id: cell

                    required property int index
                    readonly property bool center: index === 1
                    readonly property LabelMetrics metrics: [leftMetrics, centerMetrics, rightMetrics][index]
                    readonly property bool selected: renderer.view.selected === index

                    x: index === 0 ? 0 : leftMetrics.cellWidth + (index === 2 ? centerMetrics.cellWidth : 0)
                    y: 1
                    width: metrics.cellWidth
                    height: bar.height - 2

                    Rectangle {
                        anchors.fill: parent
                        anchors.leftMargin: cell.index === 0 ? 1 : 0
                        anchors.rightMargin: cell.index === 2 ? 1 : 0
                        color: cell.selected ? root.accent : root.glassEnabled ? Qt.alpha(root.surface, 0.55) : root.surface
                        visible: cell.selected || cell.center
                    }

                    Text {
                        text: cell.metrics.text
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        font: cell.metrics.font
                        color: cell.selected ? root.background : cell.center && text ? root.accent : root.foreground
                    }
                }
            }
        }
    }
}
