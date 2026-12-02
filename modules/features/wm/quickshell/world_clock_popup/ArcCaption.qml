pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: arc

    required property string text
    required property string fontFamily
    required property color ink
    readonly property int pixelSize: 9
    readonly property real rise: 4.5
    readonly property var widths: text.split("").map(character => metrics.advanceWidth(character))
    readonly property real length: widths.reduce((total, width) => total + width, 0)
    readonly property real radius: length > 0 ? length * length / (8 * Math.min(rise, length / 4)) : 1
    implicitHeight: Math.ceil(metrics.height + rise)
    implicitWidth: Math.ceil(length + metrics.height)

    FontMetrics {
        id: metrics
        font.family: arc.fontFamily
        font.pixelSize: arc.pixelSize
    }

    Repeater {
        model: arc.text.length

        Text {
            required property int index
            readonly property real angle: (arc.widths.slice(0, index).reduce((sum, width) => sum + width, 0) + width / 2 - arc.length / 2) / arc.radius
            width: arc.widths[index] ?? 0
            height: metrics.height
            x: arc.width / 2 + arc.radius * Math.sin(angle) - width / 2
            y: arc.radius * (1 - Math.cos(angle))
            rotation: angle * 180 / Math.PI
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            text: arc.text[index] ?? ""
            textFormat: Text.PlainText
            font.family: arc.fontFamily
            font.pixelSize: arc.pixelSize
            color: arc.ink
        }
    }
}
