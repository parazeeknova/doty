import QtQuick

Item {
    id: button

    required property var themeObj
    property var deed: ({})
    property var toast: null
    property string hint: ""
    property real rule: 1
    property color ruleColor: "transparent"
    property bool leftRule: false

    readonly property bool taken: toast && deed.kind === "code" && toast.copiedCode === String(deed.value)
    readonly property bool hot: (buttonMouse.containsMouse) || (toast ? toast.pointerOver(button) : false)
    readonly property string labelText: taken ? "󰄬 Copied" : String(deed.label || "")

    Rectangle {
        anchors {
            fill: parent
            topMargin: button.rule
            leftMargin: button.leftRule ? button.rule : 0
        }
        color: button.hot
            ? Qt.rgba(button.themeObj.accent.r, button.themeObj.accent.g, button.themeObj.accent.b, 0.22)
            : "transparent"

        Behavior on color {
            ColorAnimation {
                duration: 120
            }
        }
    }

    Rectangle {
        width: parent.width
        height: button.rule
        color: button.ruleColor
    }

    Rectangle {
        visible: button.leftRule
        anchors {
            left: parent.left
            top: parent.top
            bottom: parent.bottom
        }
        width: button.rule
        color: button.ruleColor
    }

    Row {
        id: content
        anchors.centerIn: parent
        anchors.verticalCenterOffset: button.rule / 2
        spacing: 5

        Text {
            id: hintText
            visible: button.hint !== ""
            text: button.hint
            textFormat: Text.PlainText
            color: button.themeObj.accent
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 9
            font.bold: true
            renderType: Text.NativeRendering
        }

        Text {
            id: label
            readonly property real room: Math.max(24, button.width - 10 - (hintText.visible ? hintText.implicitWidth + content.spacing : 0))
            readonly property bool tooLong: labelMetrics.advanceWidth > room
            width: tooLong ? room : Math.ceil(labelMetrics.advanceWidth)
            text: button.labelText
            textFormat: Text.PlainText
            elide: tooLong ? Text.ElideRight : Text.ElideNone
            color: button.hot ? button.themeObj.fg_light : button.themeObj.accent
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 9
            font.bold: button.hot
            renderType: Text.NativeRendering
        }
    }

    TextMetrics {
        id: labelMetrics
        font: label.font
        text: button.labelText
    }

    MouseArea {
        id: buttonMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            if (button.toast)
                button.toast.doDeed(button.deed);
        }
    }
}
