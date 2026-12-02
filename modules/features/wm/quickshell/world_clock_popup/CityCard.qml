pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts

Rectangle {
    id: card

    required property var clock
    required property var weather
    required property string fontFamily
    required property color background
    required property color foreground
    required property color dim
    required property color faint
    required property color sunColor
    required property bool scrubbing
    signal chosen
    signal removeRequested
    signal scrubStarted(real fraction)
    signal scrubMoved(real fraction)
    signal scrubFinished

    readonly property int rowHeight: 65
    readonly property int rowPadding: 11
    readonly property int timeColumnWidth: 64
    readonly property real fill: (clock?.daylight?.lit ? 0.10 : 0.035) + (pointer.hovered ? 0.05 : 0)
    implicitHeight: rowHeight
    color: Qt.tint(background, Qt.alpha(foreground, fill))

    HoverHandler {
        id: pointer
    }

    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.OpenHandCursor
        onClicked: card.chosen()
    }

    Column {
        id: rowLabels
        anchors.left: parent.left
        anchors.leftMargin: card.rowPadding
        anchors.right: timeBlock.left
        anchors.rightMargin: 6
        y: 10
        spacing: 3

        RowLayout {
            width: parent.width
            spacing: 5

            Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.alignment: Qt.AlignBaseline
                text: card.clock?.city.label ?? ""
                color: card.foreground
                font.family: card.fontFamily
                font.pixelSize: 12
                font.weight: Font.DemiBold
                textFormat: Text.PlainText
                elide: Text.ElideRight
            }

            Caption {
                Layout.alignment: Qt.AlignBaseline
                text: card.weather ? card.weather.temperature + "°F" : ""
                visible: text !== ""
                color: card.dim
                ToolTip {
                    visible: weatherMouse.containsMouse
                    text: "Weather data by Open-Meteo"
                    font.family: card.fontFamily
                }
                MouseArea {
                    id: weatherMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Qt.openUrlExternally("https://open-meteo.com/")
                }
            }

            Caption {
                Layout.alignment: Qt.AlignBaseline
                text: card.weather?.glyph ?? ""
                visible: text !== ""
                color: card.dim
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 10
            }
        }

        Caption {
            width: parent.width
            text: [card.clock?.date_label, card.clock?.day].filter(Boolean).join(" · ")
            color: card.faint
            elide: Text.ElideRight
        }
    }

    Column {
        id: timeBlock
        width: card.timeColumnWidth
        anchors.right: parent.right
        anchors.rightMargin: card.rowPadding
        anchors.verticalCenter: rowLabels.verticalCenter
        spacing: 1

        Row {
            anchors.right: parent.right
            spacing: 4

            Text {
                id: time
                text: card.clock?.time.split(" ")[0] ?? ""
                color: card.foreground
                font.family: card.fontFamily
                font.pixelSize: 15
                font.weight: Font.DemiBold
            }

            Caption {
                anchors.baseline: time.baseline
                text: card.clock?.time.split(" ")[1] ?? ""
                color: card.dim
            }
        }

        Caption {
            anchors.right: parent.right
            text: [card.clock?.abbreviation, card.clock?.difference].filter(Boolean).join(" ")
            color: card.faint
        }
    }

    DaylightStrip {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: card.rowPadding
        anchors.rightMargin: card.rowPadding
        y: 45
        daylight: card.clock?.daylight
        foreground: card.foreground
        background: card.color
        sunColor: card.sunColor
        scrubbing: card.scrubbing
        onScrubStarted: fraction => card.scrubStarted(fraction)
        onScrubMoved: fraction => card.scrubMoved(fraction)
        onScrubFinished: card.scrubFinished()
    }

    Rectangle {
        width: 16
        height: width
        radius: width / 2
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: 2
        anchors.topMargin: 1
        visible: pointer.hovered
        color: Qt.tint(card.background, Qt.alpha(card.foreground, remove.containsMouse ? 0.25 : 0.14))

        Text {
            anchors.centerIn: parent
            text: "×"
            color: card.foreground
            font.family: card.fontFamily
            font.pixelSize: 10
        }

        MouseArea {
            id: remove
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: card.removeRequested()
        }
    }

    component Caption: Text {
        font.family: card.fontFamily
        font.pixelSize: 9
        textFormat: Text.PlainText
    }
}
