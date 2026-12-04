import QtQuick

Item {
    id: icon

    required property int count
    required property bool vertical
    required property int slot
    required property color accent
    required property color hoverColor
    required property color background
    required property string fontFamily
    signal activated

    property real extent: count > 0 ? slot : 0
    width: vertical ? 22 : extent
    height: vertical ? extent : slot
    visible: extent > 0
    opacity: extent / slot
    clip: true

    Behavior on extent {
        NumberAnimation {
            duration: 170
            easing.type: Easing.OutCubic
        }
    }

    Text {
        id: glyph
        anchors.centerIn: parent
        text: "󰉋"
        color: input.containsMouse ? icon.hoverColor : icon.accent
        font.family: icon.fontFamily
        font.pixelSize: 12
        renderType: Text.NativeRendering
    }

    Rectangle {
        x: Math.min(parent.width - width, Math.round(glyph.x + glyph.width - 4))
        y: Math.min(parent.height - height, Math.round(glyph.y + glyph.height - 6))
        width: Math.max(7, Math.ceil(countLabel.implicitWidth) + 2)
        height: 7
        radius: 2
        color: icon.accent

        Text {
            id: countLabel
            anchors.centerIn: parent
            text: icon.count > 99 ? "99+" : Math.max(1, icon.count)
            color: icon.background
            font.family: icon.fontFamily
            font.pixelSize: 6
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
