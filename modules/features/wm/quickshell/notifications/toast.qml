import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import Quickshell

import Apos.Notifications

Item {
    id: card

    required property var themeObj
    property var row: ({})
    property var place: ({
            y: 0,
            scale: 1,
            opacity: 1,
            z: 1,
            front: true,
            hidden: false
        })
    property var scene: null
    property bool expanded: false
    property bool sole: false
    property bool paused: false
    readonly property bool hovered: cardHover.hovered || cardBodyMouse.containsMouse || closeMouse.containsMouse
    property bool selected: false
    property bool leaving: false
    property int exitDelayMs: 0
    property real exitOffsetX: 0
    property real exitScale: 1
    property real exitOpacity: 1
    property double now: Date.now()
    property real baseWidth: 280
    property real minWidth: 180
    property real maxWidth: 340
    property var actions: []

    property var hoverPos: cardHover.point.position
    readonly property real localHoverX: cardHover.hovered ? hoverPos.x : -1
    readonly property real localHoverY: cardHover.hovered ? hoverPos.y : -1

    signal expired
    signal activated
    signal dismissed
    signal codeCopied(string code)
    signal actionInvoked(string identifier)
    signal execInvoked(int index)
    signal linkOpened
    signal inlineReplySent(string text)

    function pointerOver(item) {
        if (!hovered || !item)
            return false;
        var origin = item.mapToItem(card, 0, 0);
        return localHoverX >= origin.x && localHoverX <= origin.x + item.width && localHoverY >= origin.y && localHoverY <= origin.y + item.height;
    }

    function ago() {
        var t = Number(row.ts || 0) * 1000;
        if (!t)
            return "";
        var s = Math.max(0, (now - t) / 1000);
        if (s < 60)
            return "now";
        if (s < 3600)
            return Math.round(s / 60) + "m";
        var then = new Date(t);
        var sameDay = new Date(now).toDateString() === then.toDateString();
        if (sameDay)
            return Qt.formatTime(then, "hh:mm");
        var yest = new Date(now - 86400000).toDateString() === then.toDateString();
        if (yest)
            return "yest";
        return Qt.formatDate(then, "dd/MM");
    }

    readonly property bool critical: Number(row.urgency) === 2
    readonly property bool sticky: row.sticky === true
    readonly property bool redacted: !!String((row && row.code) || "")
    readonly property bool hasBody: String(row.body || "").length > 0
    readonly property bool hasProgress: Number(row.progress) >= 0 && Number(row.progress) <= 100
    readonly property bool hasReply: row.hasInlineReply === true
    readonly property string ageText: ago()
    readonly property bool anonymous: row.app === "apos-notify" || row.app === "omarchy-action" || row.app === "notify-send"
    readonly property bool glyphLed: NotificationHelpers.invoke("summaryStartsWithGlyph", [row.summary])
    readonly property real contentPaddingY: hasBody || hasProgress ? 9 : 7

    property real contentOpacity: expanded || place.front ? 1 : 0
    Behavior on contentOpacity {
        enabled: !(card.scene && card.scene.jumping)
        NumberAnimation {
            duration: card.contentOpacity > 0 ? 150 : 75
            easing.type: Easing.OutCubic
        }
    }

    readonly property bool bodyOpen: expanded || (hovered && sole)

    readonly property var parsedActions: {
        if (actions && actions.length > 0)
            return actions;
        try {
            var raw = String(row.actionsJson || "");
            if (raw) {
                var arr = JSON.parse(raw);
                if (Array.isArray(arr))
                    return arr;
            }
        } catch (e) {}
        return [];
    }

    readonly property var deedList: NotificationHelpers.invoke("deeds", [row.codes || row.code, row.execActions, parsedActions])
    readonly property bool deedsOpen: (expanded || place.front || hovered || selected) && deedList.length > 0
    readonly property bool showDeedBar: deedList.length > 0 && (expanded || place.front)
    readonly property int deedCols: deedList.length <= 1 ? 1 : (deedList.length === 2 ? 2 : (deedList.length === 4 ? 2 : 3))
    readonly property int deedRows: deedList.length > 0 ? Math.ceil(deedList.length / deedCols) : 0
    readonly property real deedHeight: 26

    readonly property string resolvedIconUrl: {
        var named = String(row.appIcon || "");
        if (!named)
            return "";
        var direct = Quickshell.iconPath(named, true);
        if (direct)
            return direct;
        var entry = DesktopEntries.heuristicLookup(named);
        if (entry && entry.icon)
            return Quickshell.iconPath(entry.icon, true);
        return "";
    }

    readonly property string rawThumbUrl: {
        var img = String(row.image || "");
        if (!img)
            return "";
        if (img.indexOf("image://qsimage/") === 0)
            return img;
        return NotificationHelpers.invoke("imageUrl", [img]);
    }

    readonly property bool hasThumb: rawThumbUrl !== "" || resolvedIconUrl !== ""
    readonly property bool screenshotPreview: row.app === "Apostrophe" && row.summary === "Screenshot saved" && rawThumbUrl !== ""
    readonly property bool wallpaperPreview: row.app === "Apostrophe Wallpaper" && rawThumbUrl !== ""
    readonly property string glyphText: String(row.glyph || "")
    readonly property string badgeChar: {
        var src = String(row.source || row.app || "N").trim();
        return src ? src.charAt(0).toUpperCase() : "N";
    }
    readonly property bool showLeftSlot: !screenshotPreview && !glyphLed && (hasThumb || glyphText !== "" || !anonymous)

    readonly property color accentBorderColor: {
        if (card.critical)
            return card.themeObj.error;
        if (card.selected || card.hovered || card.sticky)
            return card.themeObj.accent;
        return Qt.rgba(card.themeObj.accent.r, card.themeObj.accent.g, card.themeObj.accent.b, 0.55);
    }

    readonly property color ruleColor: Qt.rgba(card.themeObj.accent.r, card.themeObj.accent.g, card.themeObj.accent.b, 0.25)

    // Countdown timer tracking when not hovered/expanded and duration > 0
    readonly property int totalDuration: Math.max(0, Number(row.duration || 0))
    property int remainingMs: totalDuration
    readonly property real countdownFrac: totalDuration > 0 ? Math.max(0, Math.min(1, remainingMs / totalDuration)) : 0

    onTotalDurationChanged: remainingMs = totalDuration

    Timer {
        id: countdownTimer
        interval: 50
        repeat: true
        running: card.totalDuration > 0 && !card.paused && !card.sticky && !card.critical && !card.hasReply
        onTriggered: {
            card.remainingMs -= interval;
            if (card.remainingMs <= 0) {
                countdownTimer.stop();
                card.expired();
            }
        }
    }

    property string copiedCode: ""
    Timer {
        id: copiedReset
        interval: 1400
        repeat: false
        onTriggered: card.copiedCode = ""
    }

    function doDeed(deed) {
        if (!deed)
            return;
        if (deed.kind === "code") {
            var code = String(deed.value || "");
            if (code) {
                Quickshell.execDetached(["wl-copy", code]);
                card.copiedCode = code;
                copiedReset.restart();
                card.codeCopied(code);
            }
        } else if (deed.kind === "exec") {
            card.execInvoked(Number(deed.value));
        } else if (deed.kind === "action") {
            card.actionInvoked(String(deed.value));
        }
    }

    function triggerKeyboardDeed(idx) {
        if (idx >= 0 && idx < deedList.length) {
            doDeed(deedList[idx]);
            return true;
        }
        return false;
    }

    // Card dimensions
    readonly property real naturalWidth: {
        if (hasBody || deedList.length > 0 || hasProgress || hasReply)
            return baseWidth;
        var slot = showLeftSlot ? 38 : 0;
        var textW = Math.max(summaryMetrics.advanceWidth, sourceLabel.visible ? sourceLabel.implicitWidth : 0);
        return Math.max(minWidth, Math.min(baseWidth, Math.ceil(slot + textW + 68)));
    }

    readonly property real cardWidth: Number(place.width || naturalWidth)
    readonly property real contentHeight: {
        var h = contentPaddingY * 2 + mainCol.implicitHeight;
        if (showDeedBar)
            h += deedRows * deedHeight;
        if (totalDuration > 0 && !sticky && !critical)
            h += 2;
        return Math.max(40, Math.ceil(h));
    }

    width: cardWidth
    height: Number(place.height || contentHeight)
    implicitWidth: naturalWidth
    implicitHeight: contentHeight

    y: Number(place.y || 0)
    z: Number(place.z || 1)
    scale: Number(place.scale || 1)
    opacity: Number(place.opacity !== undefined ? place.opacity : 1)
    transformOrigin: Item.Top

    Behavior on y {
        enabled: !(card.scene && card.scene.jumping)
        NumberAnimation {
            duration: 220
            easing.type: Easing.OutCubic
        }
    }
    Behavior on scale {
        enabled: !(card.scene && card.scene.jumping)
        NumberAnimation {
            duration: 220
            easing.type: Easing.OutCubic
        }
    }
    Behavior on opacity {
        enabled: !(card.scene && card.scene.jumping)
        NumberAnimation {
            duration: 180
            easing.type: Easing.OutCubic
        }
    }

    readonly property color cardBgColor: card.themeObj.glassEnabled ? Qt.rgba(card.themeObj.bg.r, card.themeObj.bg.g, card.themeObj.bg.b, 0.85) : card.themeObj.bg

    onLeavingChanged: {
        if (leaving) {
            exitAnim.restart();
        } else {
            exitAnim.stop();
            exitOffsetX = 0;
            exitScale = 1;
            exitOpacity = 1;
        }
    }

    SequentialAnimation {
        id: exitAnim

        PauseAnimation {
            duration: Math.max(0, card.exitDelayMs)
        }

        ParallelAnimation {
            NumberAnimation {
                target: card
                property: "exitOffsetX"
                to: card.themeObj.floatingMode ? 32 : -32
                duration: 180
                easing.type: Easing.InCubic
            }
            NumberAnimation {
                target: card
                property: "exitScale"
                to: 0.94
                duration: 180
                easing.type: Easing.InCubic
            }
            NumberAnimation {
                target: card
                property: "exitOpacity"
                to: 0
                duration: 160
                easing.type: Easing.InCubic
            }
        }
    }

    // Visual square surface plate
    Rectangle {
        id: plate
        anchors.fill: parent
        color: card.cardBgColor
        border.width: 1
        border.color: card.accentBorderColor
        radius: 0
        clip: true
        antialiasing: false
        opacity: card.exitOpacity
        scale: card.exitScale
        transform: Translate {
            x: card.exitOffsetX
        }

        HoverHandler {
            id: cardHover
        }

        Behavior on border.color {
            ColorAnimation {
                duration: 140
            }
        }

        // Whole-card click / right-click MouseArea (underneath action buttons & links)
        MouseArea {
            id: cardBodyMouse
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
            cursorShape: Qt.PointingHandCursor
            onClicked: mouse => {
                if (mouse.button === Qt.RightButton || mouse.button === Qt.MiddleButton)
                    card.dismissed();
                else
                    card.activated();
            }
        }

        Item {
            anchors.fill: parent
            opacity: card.contentOpacity

            Column {
                id: mainCol
                anchors {
                    top: parent.top
                    left: parent.left
                    right: parent.right
                    topMargin: card.contentPaddingY
                    leftMargin: 8
                    rightMargin: 8
                }
                spacing: 5

                Row {
                    width: parent.width
                    spacing: 8

                    // Left thumb / app icon / glyph / monogram slot
                    Rectangle {
                        id: iconSlot
                        visible: card.showLeftSlot
                        width: card.wallpaperPreview ? 64 : (card.hasBody || card.hasThumb ? 30 : 20)
                        height: card.wallpaperPreview ? 36 : width
                        anchors.top: parent.top
                        color: card.hasThumb ? "transparent" : card.themeObj.bg_dark
                        border.width: card.hasThumb ? 0 : 1
                        border.color: card.ruleColor
                        radius: 0

                        Image {
                            id: thumbImg
                            anchors.fill: parent
                            visible: card.rawThumbUrl !== "" || card.resolvedIconUrl !== ""
                            source: !iconSlot.visible ? "" : card.rawThumbUrl !== "" ? card.rawThumbUrl : card.resolvedIconUrl
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            smooth: true
                        }

                        Text {
                            visible: !thumbImg.visible && card.glyphText !== ""
                            anchors.centerIn: parent
                            text: card.glyphText
                            color: card.critical ? card.themeObj.error : card.themeObj.accent
                            font.family: "FiraCode Nerd Font"
                            font.pixelSize: iconSlot.width > 24 ? 15 : 11
                            renderType: Text.NativeRendering
                        }

                        Text {
                            visible: !thumbImg.visible && card.glyphText === ""
                            anchors.centerIn: parent
                            text: card.badgeChar
                            color: card.themeObj.accent
                            font.family: "FiraCode Nerd Font"
                            font.pixelSize: 12
                            font.bold: true
                            renderType: Text.NativeRendering
                        }
                    }

                    // Header + summary + body + progress + inline reply
                    Column {
                        width: parent.width - (iconSlot.visible ? iconSlot.width + 8 : 0)
                        spacing: 3

                        // Top row: App source + urgent/sticky pill + summary + close/age
                        Item {
                            width: parent.width
                            height: Math.max(14, titleCol.implicitHeight, topRightMeta.implicitHeight)

                            Row {
                                id: topRightMeta
                                anchors.right: parent.right
                                anchors.top: parent.top
                                spacing: 5

                                Text {
                                    visible: card.redacted
                                    text: "OTP"
                                    color: card.themeObj.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }

                                Text {
                                    id: ageLabel
                                    visible: !card.hovered && card.ageText !== ""
                                    text: card.ageText
                                    color: card.themeObj.fg
                                    opacity: 0.55
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    renderType: Text.NativeRendering
                                }

                                Item {
                                    id: closeBtn
                                    width: 14
                                    height: 14
                                    visible: card.hovered || card.selected

                                    Rectangle {
                                        anchors.fill: parent
                                        color: closeMouse.containsMouse ? Qt.rgba(card.themeObj.error.r, card.themeObj.error.g, card.themeObj.error.b, 0.25) : "transparent"
                                        border.width: closeMouse.containsMouse ? 1 : 0
                                        border.color: card.themeObj.error
                                        radius: 0
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "✕"
                                        color: closeMouse.containsMouse ? card.themeObj.error : card.themeObj.fg_light
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering
                                    }

                                    MouseArea {
                                        id: closeMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: card.dismissed()
                                    }
                                }
                            }

                            Column {
                                id: titleCol
                                anchors.left: parent.left
                                anchors.right: topRightMeta.left
                                anchors.rightMargin: 6
                                spacing: 2

                                Text {
                                    id: sourceLabel
                                    visible: !card.anonymous && String(card.row.source || card.row.app || "") !== ""
                                    width: parent.width
                                    text: String(card.row.source || card.row.app || "")
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    color: card.critical ? card.themeObj.error : card.themeObj.accent
                                    opacity: 0.78
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }

                                Text {
                                    id: headerTitle
                                    width: parent.width
                                    text: String(card.row.summary || "")
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    maximumLineCount: card.bodyOpen ? 2 : 1
                                    wrapMode: card.bodyOpen ? Text.Wrap : Text.NoWrap
                                    color: card.critical ? card.themeObj.error : card.themeObj.fg_light
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 10
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }
                            }
                        }

                        Flickable {
                            id: bodyScroll
                            visible: card.hasBody
                            width: parent.width
                            height: Math.min(contentHeight, card.bodyOpen ? 120 : Math.ceil(bodyFont.height + bodyFont.lineSpacing))
                            contentWidth: width
                            contentHeight: Math.ceil(bodyText.implicitHeight)
                            clip: true
                            interactive: card.bodyOpen && contentHeight > height
                            flickableDirection: Flickable.VerticalFlick
                            boundsBehavior: Flickable.StopAtBounds
                            acceptedButtons: Qt.NoButton

                            onInteractiveChanged: {
                                if (!interactive) {
                                    cancelFlick();
                                    contentY = originY;
                                }
                            }

                            ScrollBar.vertical: ScrollBar {
                                policy: bodyScroll.interactive ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                                width: 4
                            }

                            FontMetrics {
                                id: bodyFont
                                font: bodyText.font
                            }

                            Text {
                                id: bodyText
                                width: bodyScroll.width - (card.bodyOpen ? 6 : 0)
                                text: String(card.row.bodyRich || card.row.body || "")
                                textFormat: Text.RichText
                                wrapMode: Text.Wrap
                                color: card.themeObj.fg_light
                                opacity: 0.88
                                linkColor: card.themeObj.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 9
                                renderType: Text.NativeRendering
                                onLinkActivated: url => {
                                    if (NotificationHelpers.openExternalUrl(url))
                                        card.linkOpened();
                                }
                            }
                        }

                        // Progress Bar (if hint `value` / `progress` 0..100 is present)
                        Item {
                            visible: card.hasProgress
                            width: parent.width
                            height: 12

                            Rectangle {
                                anchors.left: parent.left
                                anchors.right: progPct.left
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                height: 4
                                color: card.themeObj.bg_dark
                                border.width: 1
                                border.color: card.ruleColor
                                radius: 0

                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    width: Math.round(parent.width * (Number(card.row.progress || 0) / 100))
                                    color: card.themeObj.accent
                                    radius: 0
                                }
                            }

                            Text {
                                id: progPct
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: Number(card.row.progress || 0) + "%"
                                color: card.themeObj.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 8
                                font.bold: true
                                renderType: Text.NativeRendering
                            }
                        }

                        // Inline Reply Box (if sender sets inline-reply capability)
                        Row {
                            id: replyRow
                            visible: card.hasReply && (card.hovered || card.expanded || card.selected || card.sole)
                            width: parent.width
                            height: visible ? 22 : 0
                            spacing: 4

                            Rectangle {
                                width: parent.width - sendBtn.width - 4
                                height: 22
                                color: card.themeObj.bg_dark
                                border.width: 1
                                border.color: replyInput.activeFocus ? card.themeObj.accent : card.ruleColor
                                radius: 0

                                TextInput {
                                    id: replyInput
                                    anchors.fill: parent
                                    anchors.leftMargin: 6
                                    anchors.rightMargin: 6
                                    verticalAlignment: TextInput.AlignVCenter
                                    color: card.themeObj.fg_light
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 9
                                    clip: true
                                    onAccepted: {
                                        var txt = text.trim();
                                        if (txt !== "") {
                                            card.inlineReplySent(txt);
                                            text = "";
                                        }
                                    }

                                    Text {
                                        anchors.fill: parent
                                        verticalAlignment: Text.AlignVCenter
                                        visible: !replyInput.text && !replyInput.activeFocus
                                        text: String(card.row.inlineReplyPlaceholder || "Reply...")
                                        color: card.themeObj.fg
                                        opacity: 0.45
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                    }
                                }
                            }

                            Rectangle {
                                id: sendBtn
                                width: 42
                                height: 22
                                color: sendMouse.containsMouse ? card.themeObj.accent : card.themeObj.bg_dark
                                border.width: 1
                                border.color: card.themeObj.accent
                                radius: 0

                                Text {
                                    anchors.centerIn: parent
                                    text: "Send"
                                    color: sendMouse.containsMouse ? card.themeObj.bg : card.themeObj.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: sendMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        var txt = replyInput.text.trim();
                                        if (txt !== "") {
                                            card.inlineReplySent(txt);
                                            replyInput.text = "";
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Image {
                    visible: card.screenshotPreview && status !== Image.Error
                    width: parent.width
                    height: 140
                    source: card.screenshotPreview ? card.rawThumbUrl : ""
                    sourceSize: Qt.size(560, 280)
                    fillMode: Image.PreserveAspectFit
                    asynchronous: true
                }
            }

            // Bottom Action Buttons Grid (up to 4 buttons: OTP copy, --action, or D-Bus actions)
            Item {
                id: deedContainer
                visible: card.showDeedBar
                anchors {
                    left: parent.left
                    right: parent.right
                    bottom: countdownTrack.visible ? countdownTrack.top : parent.bottom
                }
                height: card.showDeedBar ? (card.deedRows * card.deedHeight) : 0

                Grid {
                    anchors.fill: parent
                    columns: card.deedCols

                    Repeater {
                        model: card.deedList

                        delegate: DeedButton {
                            required property var modelData
                            required property int index
                            themeObj: card.themeObj
                            toast: card
                            deed: modelData
                            hint: (card.scene && card.scene.keyboardMode && card.selected && index < 9) ? String(index + 1) : ""
                            ruleColor: card.ruleColor
                            leftRule: (index % card.deedCols) !== 0
                            width: Math.floor(deedContainer.width / card.deedCols)
                            height: card.deedHeight
                        }
                    }
                }
            }

            // Bottom subtle countdown bar
            Rectangle {
                id: countdownTrack
                visible: card.totalDuration > 0 && !card.sticky && !card.critical
                anchors {
                    left: parent.left
                    right: parent.right
                    bottom: parent.bottom
                }
                height: 2
                color: card.ruleColor

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: Math.round(parent.width * card.countdownFrac)
                    color: card.paused ? Qt.rgba(card.themeObj.accent.r, card.themeObj.accent.g, card.themeObj.accent.b, 0.5) : card.themeObj.accent
                }
            }
        }
    }

    TextMetrics {
        id: summaryMetrics
        font: headerTitle.font
        text: String(card.row.summary || "")
    }
}
