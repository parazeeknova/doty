import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import "connectivity" as Panel

Button {
    id: presetRow

    property string rowName: ""
    property bool rowActive: false
    property var dotColors: []
    signal triggered

    readonly property color presetAccent: (dotColors && dotColors.length > 3) ? Qt.color(dotColors[3]) : Panel.Colors.accent
    readonly property bool isLight: dotColors && dotColors.length > 0 && isLightTheme(dotColors[0])

    Layout.fillWidth: true
    implicitHeight: 17
    padding: 0
    leftPadding: 6
    rightPadding: 5
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    Accessible.name: rowName + (rowActive ? ", active" : "")
    Keys.onReturnPressed: clicked()
    Keys.onEnterPressed: clicked()
    onClicked: triggered()

    function isLightTheme(colorStr) {
        var c = Qt.color(colorStr);
        var luminance = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b;
        return luminance > 0.5;
    }

    function getIcon(name) {
        var n = name.toLowerCase();
        if (n.indexOf("auto") !== -1)
            return "󰸉";
        if (n.indexOf("catppuccin") !== -1)
            return "󰄛";
        if (n.indexOf("dracula") !== -1)
            return "󰊠";
        if (n.indexOf("everforest") !== -1)
            return "󰐅";
        if (n.indexOf("gruvbox") !== -1)
            return "󰛊";
        if (n.indexOf("kanagawa") !== -1)
            return "󰈉";
        if (n.indexOf("monokai") !== -1)
            return "󰅩";
        if (n.indexOf("nord") !== -1)
            return "󰖘";
        if (n.indexOf("one-dark") !== -1 || n.indexOf("onedark") !== -1 || n.indexOf("one_dark") !== -1)
            return "󰘦";
        if (n.indexOf("rose") !== -1 || n.indexOf("pine") !== -1)
            return "󰄗";
        if (n.indexOf("solarized") !== -1)
            return "󰖨";
        if (n.indexOf("tokyonight") !== -1 || n.indexOf("tokyo") !== -1)
            return "󰖔";
        if (n.indexOf("ayu") !== -1)
            return "󰆧";
        return "󰏘";
    }

    background: Rectangle {
        color: presetRow.rowActive || presetRow.down ? Panel.Colors.highlight : presetRow.hovered ? Panel.Colors.line : "transparent"
        border.width: presetRow.visualFocus ? 1 : 0
        border.color: Panel.Colors.accent

        Rectangle {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: 2
            color: presetRow.presetAccent
            visible: presetRow.rowActive || presetRow.hovered || presetRow.visualFocus
        }
    }

    contentItem: RowLayout {
        spacing: 5

        Panel.Caption {
            text: presetRow.rowActive ? "󰄬" : presetRow.getIcon(presetRow.rowName)
            color: presetRow.rowActive || presetRow.hovered || presetRow.visualFocus ? Panel.Colors.accent : Panel.Colors.muted
        }

        Panel.Caption {
            Layout.fillWidth: true
            text: presetRow.isLight ? (presetRow.rowName + " 󰖨") : presetRow.rowName
            font.bold: presetRow.rowActive
            elide: Text.ElideRight
        }

        Row {
            spacing: 2
            opacity: presetRow.rowActive || presetRow.hovered || presetRow.visualFocus ? 1.0 : 0.72

            Repeater {
                model: presetRow.dotColors

                delegate: Rectangle {
                    required property var modelData
                    width: 6
                    height: 6
                    color: modelData
                    border.width: 1
                    border.color: Qt.rgba(Panel.Colors.accent.r, Panel.Colors.accent.g, Panel.Colors.accent.b, 0.2)
                }
            }
        }
    }
}
