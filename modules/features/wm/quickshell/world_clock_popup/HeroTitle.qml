pragma ComponentBehavior: Bound

import QtQuick

Column {
    id: hero

    required property string caption
    required property string fontFamily
    required property var frame
    required property color foreground
    required property color dim
    required property color background
    required property bool expanded
    signal globeClicked

    spacing: 5

    ArcCaption {
        width: hero.width
        text: hero.caption
        fontFamily: hero.fontFamily
        ink: hero.dim
    }

    Row {
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: 8

        TitleWord {
            text: "World"
        }

        Item {
            anchors.verticalCenter: parent.verticalCenter
            width: 28
            height: 28

            WorldGlobe {
                anchors.fill: parent
                rotation: 23.44
                visible: !hero.expanded
                interactive: false
                miniature: true
                frame: hero.frame
                selected: ""
                accent: hit.containsMouse ? hero.foreground : Qt.tint(hero.foreground, Qt.alpha(hero.dim, 0.15))
                ocean: hero.background
            }

            Text {
                anchors.centerIn: parent
                visible: hero.expanded
                text: "×"
                color: hit.containsMouse ? hero.foreground : hero.dim
                font.family: hero.fontFamily
                font.pixelSize: 22
            }

            MouseArea {
                id: hit
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: hero.globeClicked()
            }
        }

        TitleWord {
            text: "Clock"
        }
    }

    component TitleWord: Text {
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        color: hero.foreground
        font.family: hero.fontFamily
        font.pixelSize: 13
        font.weight: Font.DemiBold
    }
}
