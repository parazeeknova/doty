import QtQuick

Item {
    id: icon

    required property int count
    required property bool vertical
    required property var themeObj
    required property string fontFamily
    signal activated

    property real extent: count > 0 ? 25 : 0
    width: vertical ? 22 : extent
    height: vertical ? extent : 20
    visible: extent > 0
    opacity: extent / 25
    clip: true

    Behavior on extent {
        NumberAnimation {
            duration: 170
            easing.type: Easing.OutCubic
        }
    }

    Text {
        anchors.centerIn: parent
        anchors.horizontalCenterOffset: -2
        anchors.verticalCenterOffset: -1
        text: "󰉋"
        color: input.containsMouse ? icon.themeObj.fg : icon.themeObj.accent
        font.family: icon.fontFamily
        font.pixelSize: 15
    }

    Rectangle {
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 2
        width: Math.max(12, countLabel.implicitWidth + 4)
        height: 11
        radius: 4
        color: icon.themeObj.accent

        Text {
            id: countLabel
            anchors.centerIn: parent
            text: icon.count > 99 ? "99+" : icon.count
            color: icon.themeObj.bg
            font.family: icon.fontFamily
            font.pixelSize: 8
            font.bold: true
        }
    }

    MouseArea {
        id: input
        anchors.fill: parent
        enabled: icon.count > 0
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: icon.activated()
    }
}
