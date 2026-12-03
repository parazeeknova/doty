import QtQuick
import Quickshell
import Quickshell.Wayland

PanelWindow {
    id: tipWin

    required property var themeObj
    required property string barFont
    required property var barWin
    required property var barBody
    property bool verticalBar: true
    property int hoverDelayMs: 1500
    property var anchorItem: null
    property var pendingItem: null
    property string labelText: ""
    property string shortcutText: ""
    property string pendingLabel: ""
    property string pendingShortcut: ""
    property bool showing: false
    property real animOpacity: 0
    property real animSlide: -4
    property int targetX: 0
    property int targetY: 0

    function updatePosition() {
        var target = tipWin.anchorItem ? tipWin.anchorItem : tipWin.barBody;
        if (!target || !tipWin.barWin || !tipWin.barBody || !tipWin.barBody.parent)
            return;
        var pt = target.mapToItem(tipWin.barBody.parent, 0, 0);
        var scrW = tipWin.screen ? tipWin.screen.width : 1920;
        var scrH = tipWin.screen ? tipWin.screen.height : 1080;
        if (tipWin.verticalBar) {
            var leftEdge = tipWin.barWin.margins.left + tipWin.barWin.width;
            var centerY = tipWin.barWin.margins.top + pt.y + target.height / 2;
            var rawY = Math.round(centerY - tipCard.implicitHeight / 2);
            tipWin.targetX = leftEdge;
            tipWin.targetY = Math.max(2, Math.min(scrH - tipCard.implicitHeight - 2, rawY));
        } else {
            var topEdge = tipWin.barWin.margins.top + tipWin.barWin.height;
            var centerX = tipWin.barWin.margins.left + pt.x + target.width / 2;
            var rawX = Math.round(centerX - tipCard.implicitWidth / 2);
            tipWin.targetX = Math.max(2, Math.min(scrW - tipCard.implicitWidth - 2, rawX));
            tipWin.targetY = topEdge;
        }
    }

    function applyPending() {
        if (!tipWin.pendingItem)
            return;
        anchorItem = tipWin.pendingItem;
        labelText = tipWin.pendingLabel;
        shortcutText = tipWin.pendingShortcut;
        updatePosition();
    }

    function showFor(item, label, shortcut) {
        if (!item)
            return;
        hideTimer.stop();
        pendingItem = item;
        pendingLabel = label || "";
        pendingShortcut = shortcut || "";
        if (tipWin.showing) {
            showDelayTimer.stop();
            applyPending();
        } else {
            showDelayTimer.restart();
        }
    }

    function hideFor(item) {
        if (!item || pendingItem === item) {
            showDelayTimer.stop();
            pendingItem = null;
        }
        if (!item || anchorItem === item)
            hideTimer.restart();
    }

    function clearNow() {
        showDelayTimer.stop();
        hideTimer.stop();
        pendingItem = null;
        showing = false;
        showAnim.stop();
        hideAnim.restart();
    }

    screen: tipWin.barWin ? tipWin.barWin.screen : null
    visible: tipWin.anchorItem !== null && (tipWin.showing || tipWin.animOpacity > 0)
    color: "transparent"
    focusable: false
    exclusionMode: PanelWindow.ExclusionMode.Ignore
    WlrLayershell.namespace: tipWin.verticalBar ? "quickshell-bar-tooltip-left" : "quickshell-bar-tooltip-top"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region {}

    anchors {
        top: true
        left: true
    }

    margins {
        left: tipWin.targetX
        top: tipWin.targetY
    }

    implicitWidth: Math.ceil(tipCard.implicitWidth) + (tipWin.verticalBar ? 6 : 0)
    implicitHeight: Math.ceil(tipCard.implicitHeight) + (tipWin.verticalBar ? 0 : 6)

    Timer {
        id: showDelayTimer
        interval: tipWin.hoverDelayMs
        repeat: false
        onTriggered: {
            if (!tipWin.pendingItem)
                return;
            tipWin.applyPending();
            tipWin.showing = true;
            hideAnim.stop();
            tipWin.animOpacity = 0;
            tipWin.animSlide = -4;
            showAnim.restart();
        }
    }

    Timer {
        id: hideTimer
        interval: 55
        repeat: false
        onTriggered: {
            tipWin.showing = false;
            showAnim.stop();
            hideAnim.restart();
        }
    }

    ParallelAnimation {
        id: showAnim

        NumberAnimation {
            target: tipWin
            property: "animOpacity"
            from: 0
            to: 1
            duration: 140
            easing.type: Easing.OutCubic
        }

        NumberAnimation {
            target: tipWin
            property: "animSlide"
            from: -4
            to: 0
            duration: 160
            easing.type: Easing.OutCubic
        }
    }

    ParallelAnimation {
        id: hideAnim

        NumberAnimation {
            target: tipWin
            property: "animOpacity"
            from: tipWin.animOpacity
            to: 0
            duration: 100
            easing.type: Easing.InCubic
        }

        NumberAnimation {
            target: tipWin
            property: "animSlide"
            from: tipWin.animSlide
            to: -4
            duration: 100
            easing.type: Easing.InCubic
        }
    }

    Rectangle {
        id: tipCard

        x: tipWin.verticalBar ? (4 + tipWin.animSlide) : 0
        y: tipWin.verticalBar ? 0 : (4 + tipWin.animSlide)
        implicitWidth: tipRow.implicitWidth + 12
        implicitHeight: tipRow.implicitHeight + 8
        opacity: tipWin.animOpacity
        color: tipWin.themeObj ? tipWin.themeObj.popupBgColor : "#121210"
        border.width: 1
        border.color: tipWin.themeObj ? tipWin.themeObj.accent : "#a8995a"
        radius: 0
        antialiasing: false

        onImplicitWidthChanged: {
            if (!tipWin.verticalBar && tipWin.showing)
                tipWin.updatePosition();
        }

        Row {
            id: tipRow
            anchors.centerIn: parent
            spacing: 6

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: tipWin.labelText
                color: tipWin.themeObj ? tipWin.themeObj.fg_light : "#d5c4a1"
                font.family: tipWin.barFont
                font.pixelSize: 9
                renderType: Text.NativeRendering
            }

            Rectangle {
                visible: tipWin.shortcutText !== ""
                anchors.verticalCenter: parent.verticalCenter
                implicitWidth: keyText.implicitWidth + 8
                implicitHeight: keyText.implicitHeight + 3
                color: tipWin.themeObj ? Qt.rgba(tipWin.themeObj.accent.r, tipWin.themeObj.accent.g, tipWin.themeObj.accent.b, 0.16) : "#22a8995a"
                border.width: 1
                border.color: tipWin.themeObj ? Qt.rgba(tipWin.themeObj.accent.r, tipWin.themeObj.accent.g, tipWin.themeObj.accent.b, 0.5) : "#80a8995a"
                radius: 0

                Text {
                    id: keyText
                    anchors.centerIn: parent
                    text: tipWin.shortcutText
                    color: tipWin.themeObj ? tipWin.themeObj.accent : "#a8995a"
                    font.family: tipWin.barFont
                    font.pixelSize: 8
                    font.bold: true
                    renderType: Text.NativeRendering
                }
            }
        }
    }
}
