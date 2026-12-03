pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: label

    required property WeatherFeed feed
    required property BarTooltip tooltip
    required property color foreground
    required property color accent
    property string fontFamily: "FiraCode Nerd Font"
    property real fontPointSize: 7.2
    property bool vertical: false

    visible: feed.available
    implicitWidth: vertical ? 22 : (feed.available ? Math.ceil(horizontalRow.implicitWidth) + 12 : 0)
    implicitHeight: vertical ? (feed.available ? Math.ceil(verticalCol.implicitHeight) + 12 : 0) : 20

    component GlyphText: Text {
        text: label.feed.glyph
        color: pointer.hovered ? label.foreground : label.accent
        font.family: label.fontFamily
        font.pointSize: label.fontPointSize + 1.5
        font.hintingPreference: Font.PreferVerticalHinting
        renderType: Text.NativeRendering

        Behavior on color {
            ColorAnimation {
                duration: 110
            }
        }
    }

    component TempText: Text {
        text: label.feed.temperature
        color: label.foreground
        font.family: label.fontFamily
        font.pointSize: label.fontPointSize
        font.hintingPreference: Font.PreferVerticalHinting
        renderType: Text.NativeRendering
    }

    Row {
        id: horizontalRow
        visible: !label.vertical
        anchors.centerIn: parent
        spacing: 4

        GlyphText {
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 1
        }

        TempText {
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 1
        }
    }

    Column {
        id: verticalCol
        visible: label.vertical
        anchors.centerIn: parent
        spacing: 4

        Item {
            width: 22
            height: Math.ceil(verticalGlyph.implicitWidth)

            GlyphText {
                id: verticalGlyph
                anchors.centerIn: parent
                rotation: 90
            }
        }

        Item {
            width: 22
            height: Math.ceil(verticalTemp.implicitWidth)

            TempText {
                id: verticalTemp
                anchors.centerIn: parent
                rotation: 90
            }
        }
    }

    HoverHandler {
        id: pointer
        onHoveredChanged: if (hovered)
            label.tooltip.showFor(label, "Weather", label.feed.tooltip)
        else
            label.tooltip.hideFor(label)
    }
}
