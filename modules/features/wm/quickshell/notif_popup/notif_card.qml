import QtQuick
import Quickshell

Rectangle {
    id: card

    required property var itemData
    property bool isHistory: false
    required property var themeObj
    property var expandedMap: ({})
    property bool keyboardFocused: false

    signal toggleExpand(string expandKey)
    signal dismissClicked(string notifKey)
    signal activateClicked(string notifKey)
    signal actionClicked(string notifKey, string actionId)

    readonly property string notifKey: String((itemData && (itemData.key || itemData.id)) || "")
    readonly property string expandKey: notifKey + (isHistory ? "_hist" : "")
    readonly property bool isExpanded: !!(expandedMap && expandedMap[expandKey])
    readonly property bool critical: itemData && itemData.urgency === "critical"
    readonly property bool sticky: !!(itemData && itemData.sticky)
    readonly property string appName: String((itemData && itemData.app_name) || "")
    readonly property string sourceName: String((itemData && (itemData.source || itemData.app_name)) || "")
    readonly property bool anonymous: appName === "doty-notify" || appName === "omarchy-action" || appName === "notify-send"
    readonly property string rawIcon: String((itemData && itemData.app_icon) || "")
    readonly property string glyphText: String((itemData && itemData.glyph) || "")
    readonly property string resolvedIconSource: {
        if (!rawIcon)
            return "";
        if (rawIcon.indexOf("/") === 0)
            return "file://" + rawIcon;
        if (rawIcon.indexOf("file://") === 0 || rawIcon.indexOf("image://") === 0)
            return rawIcon;
        return "image://icon/" + rawIcon;
    }
    readonly property bool hasImage: resolvedIconSource !== ""
    readonly property bool hasBody: String((itemData && itemData.body) || "") !== ""
    readonly property bool showLeftSlot: hasImage || glyphText !== "" || (!anonymous && sourceName !== "")
    readonly property string badgeChar: {
        var s = sourceName.trim();
        return s ? s.charAt(0).toUpperCase() : "N";
    }
    readonly property bool hovered: enabled && cardHover.hovered
    readonly property bool showDismiss: !isHistory && (hovered || keyboardFocused)
    readonly property color accent: critical ? themeObj.error : themeObj.accent

    width: parent ? parent.width : 220
    height: boxCol.implicitHeight + 16
    color: Qt.alpha(accent, keyboardFocused ? 0.16 : hovered ? 0.105 : critical || sticky ? 0.075 : isHistory ? 0.024 : 0.043)

    Behavior on color {
        ColorAnimation {
            duration: 155
            easing.type: Easing.OutCubic
        }
    }

    HoverHandler {
        id: cardHover
    }

    // Whole-card click / right-click for Active notifications (matches toast.qml)
    MouseArea {
        id: bodyMouse
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        cursorShape: card.isHistory ? Qt.ArrowCursor : Qt.PointingHandCursor
        onClicked: mouse => {
            if (card.isHistory)
                return;
            if (mouse.button === Qt.RightButton || mouse.button === Qt.MiddleButton)
                card.dismissClicked(card.notifKey);
            else
                card.activateClicked(card.notifKey);
        }
    }

    Column {
        id: boxCol
        anchors {
            top: parent.top
            left: parent.left
            right: parent.right
            topMargin: 8
            leftMargin: 8
            rightMargin: 10
        }
        spacing: 4

        transform: Translate {
            x: card.hovered ? 2 : 0
            Behavior on x {
                NumberAnimation {
                    duration: 155
                    easing.type: Easing.OutCubic
                }
            }
        }

        Row {
            width: parent.width
            spacing: 7

            // Left icon / glyph / monogram slot (toast.qml style)
            Rectangle {
                id: iconSlot
                visible: card.showLeftSlot
                width: (card.hasBody || card.hasImage) ? 24 : 18
                height: width
                anchors.top: parent.top
                color: card.hasImage ? "transparent" : Qt.alpha(card.accent, card.hovered ? 0.15 : 0.08)
                Behavior on color {
                    ColorAnimation {
                        duration: 155
                    }
                }

                Image {
                    id: iconImg
                    anchors.fill: parent
                    visible: card.hasImage && status !== Image.Error
                    source: card.resolvedIconSource
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    smooth: true
                }

                Text {
                    visible: !iconImg.visible && card.glyphText !== ""
                    anchors.centerIn: parent
                    text: card.glyphText
                    color: card.critical ? card.themeObj.error : card.themeObj.accent
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: iconSlot.width > 20 ? 12 : 10
                    renderType: Text.NativeRendering
                }

                Text {
                    visible: !iconImg.visible && card.glyphText === ""
                    anchors.centerIn: parent
                    text: card.badgeChar
                    color: card.themeObj.accent
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 10
                    font.bold: true
                    renderType: Text.NativeRendering
                }
            }

            // Source label + summary + right-aligned age / close button
            Column {
                width: parent.width - (iconSlot.visible ? iconSlot.width + 7 : 0)
                spacing: 2

                Item {
                    width: parent.width
                    height: Math.max(13, titleCol.implicitHeight, topRightMeta.implicitHeight)

                    Item {
                        id: topRightMeta
                        anchors.right: parent.right
                        anchors.top: parent.top
                        width: Math.max(card.isHistory ? 0 : 16, ageLabel.implicitWidth)
                        height: Math.max(15, ageLabel.implicitHeight)

                        Text {
                            id: ageLabel
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            text: String((card.itemData && card.itemData.age_text) || "")
                            color: card.themeObj.secondary
                            opacity: card.showDismiss ? 0 : 0.76
                            font.family: "FiraCode Nerd Font"
                            font.pixelSize: 7
                            renderType: Text.NativeRendering
                            Behavior on opacity {
                                NumberAnimation {
                                    duration: 120
                                }
                            }
                        }

                        Rectangle {
                            id: closeBtn
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: 16
                            height: 15
                            opacity: card.showDismiss ? 1 : 0
                            enabled: card.showDismiss
                            visible: opacity > 0
                            color: closeMouse.containsMouse ? Qt.alpha(card.themeObj.error, 0.16) : "transparent"

                            Behavior on opacity {
                                NumberAnimation {
                                    duration: 120
                                }
                            }
                            Behavior on color {
                                ColorAnimation {
                                    duration: 125
                                }
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "✕"
                                color: closeMouse.containsMouse ? card.themeObj.error : card.themeObj.fg_light
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 10
                                renderType: Text.NativeRendering
                            }

                            MouseArea {
                                id: closeMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: card.dismissClicked(card.notifKey)
                            }
                        }
                    }

                    Column {
                        id: titleCol
                        anchors.left: parent.left
                        anchors.right: topRightMeta.left
                        anchors.rightMargin: 5
                        spacing: 1

                        Text {
                            visible: !card.anonymous && card.sourceName !== ""
                            width: parent.width
                            text: card.sourceName
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            color: card.critical ? card.themeObj.error : card.themeObj.accent
                            opacity: card.isHistory ? 0.68 : 0.82
                            font.family: "FiraCode Nerd Font"
                            font.pixelSize: 7
                            font.bold: true
                            renderType: Text.NativeRendering
                        }

                        Text {
                            width: parent.width
                            text: String((card.itemData && card.itemData.summary) || "")
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            maximumLineCount: card.isExpanded ? 2 : 1
                            wrapMode: card.isExpanded ? Text.Wrap : Text.NoWrap
                            color: card.critical ? card.themeObj.error : card.themeObj.fg_light
                            opacity: card.isHistory ? 0.86 : 1.0
                            font.family: "FiraCode Nerd Font"
                            font.pixelSize: 9
                            font.bold: true
                            renderType: Text.NativeRendering
                        }
                    }
                }

                // Body
                Text {
                    id: bodyText
                    visible: card.hasBody
                    width: parent.width
                    text: String((card.itemData && card.itemData.body) || "")
                    textFormat: Text.AutoText
                    wrapMode: Text.Wrap
                    maximumLineCount: card.isExpanded ? 24 : 2
                    elide: Text.ElideRight
                    color: card.themeObj.fg_light
                    opacity: card.isHistory ? 0.72 : 0.86
                    linkColor: card.themeObj.accent
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 8
                    renderType: Text.NativeRendering
                    onLinkActivated: url => Qt.openUrlExternally(url)
                }

                Item {
                    width: parent.width
                    height: 10
                    visible: card.hasBody && (String(card.itemData.body || "").length > 52 || String(card.itemData.body || "").indexOf("\n") >= 0)

                    Text {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: card.isExpanded ? "show less" : "show more"
                        color: moreMouse.containsMouse ? card.themeObj.fg : card.themeObj.accent
                        opacity: 0.85
                        font.family: "FiraCode Nerd Font"
                        font.pixelSize: 7
                        font.bold: true
                        renderType: Text.NativeRendering
                        Behavior on color {
                            ColorAnimation {
                                duration: 125
                            }
                        }

                        MouseArea {
                            id: moreMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: card.toggleExpand(card.expandKey)
                        }
                    }
                }

                // Action chips (Active cards, matching toast.qml DeedButton style)
                Flow {
                    width: parent.width
                    spacing: 4
                    visible: !card.isHistory && card.itemData && card.itemData.actions && card.itemData.actions.length > 0

                    Repeater {
                        model: (card.itemData && card.itemData.actions) || []

                        delegate: Rectangle {
                            id: actChip
                            required property var modelData
                            height: 18
                            width: Math.min(parent.width, actLbl.implicitWidth + 12)
                            color: Qt.alpha(card.themeObj.accent, actMouse.containsMouse ? 0.16 : 0.07)
                            Behavior on color {
                                ColorAnimation {
                                    duration: 125
                                }
                            }

                            Text {
                                id: actLbl
                                anchors.centerIn: parent
                                width: Math.min(implicitWidth, parent.width - 12)
                                elide: Text.ElideRight
                                text: String(actChip.modelData.label || "")
                                color: actMouse.containsMouse ? card.themeObj.fg : card.themeObj.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 7
                                font.bold: true
                                renderType: Text.NativeRendering
                                Behavior on color {
                                    ColorAnimation {
                                        duration: 125
                                    }
                                }
                            }

                            MouseArea {
                                id: actMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: card.actionClicked(card.notifKey, String(actChip.modelData.id || ""))
                            }
                        }
                    }
                }
            }
        }
    }
}
