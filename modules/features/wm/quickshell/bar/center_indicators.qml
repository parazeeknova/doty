pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: group

    required property bool vertical
    required property bool floatingMode
    required property bool caffeineActive
    required property bool worldClockActive
    required property bool dateHovered
    required property string fontFamily
    required property color accent
    required property color hoverColor
    required property var tooltip
    required property UpdateStatus updateStatus
    property bool showCaffeine: true
    property bool stashOpen: false
    signal activated(string indicator, Item button)

    readonly property int slot: 20
    readonly property var order: ["layout", "world", "stash", "caffeine"]
    property var activeOrder: []
    readonly property var shownActiveOrder: {
        const visibleIndicators = activeOrder.filter(indicator => showCaffeine || indicator !== "caffeine");
        return updateStatus.running ? ["update"].concat(visibleIndicators) : visibleIndicators;
    }
    readonly property var inactiveOrder: order.filter(indicator => (showCaffeine || indicator !== "caffeine") && !activeOrder.includes(indicator))
    readonly property int activeExtent: shownActiveOrder.length * slot
    readonly property real shownExtent: activeExtent + inactiveBlock.extent
    property bool revealHeld: false

    implicitWidth: vertical ? 22 : (order.length + (updateStatus.running ? 1 : 0)) * slot
    implicitHeight: vertical ? (order.length + (updateStatus.running ? 1 : 0)) * slot : 20

    function isActive(indicator) {
        if (indicator === "layout")
            return floatingMode;
        if (indicator === "world")
            return worldClockActive;
        return indicator === "stash" || (indicator === "caffeine" && caffeineActive);
    }

    function syncActiveOrder() {
        const kept = activeOrder.filter(indicator => isActive(indicator));
        const added = order.filter(indicator => isActive(indicator) && !kept.includes(indicator));
        if (kept.length !== activeOrder.length || added.length)
            activeOrder = added.concat(kept);
    }

    function updateReveal() {
        if (enabled && (pointer.hovered || dateHovered)) {
            hideDelay.stop();
            revealHeld = true;
        } else {
            hideDelay.restart();
        }
    }

    Component.onCompleted: syncActiveOrder()
    onFloatingModeChanged: syncActiveOrder()
    onCaffeineActiveChanged: syncActiveOrder()
    onWorldClockActiveChanged: syncActiveOrder()
    onDateHoveredChanged: updateReveal()
    onEnabledChanged: updateReveal()

    HoverHandler {
        id: pointer
        onHoveredChanged: group.updateReveal()
    }

    Timer {
        id: hideDelay
        interval: 120
        onTriggered: group.revealHeld = false
    }

    Item {
        id: inactiveBlock
        property real extent: group.revealHeld ? group.inactiveOrder.length * group.slot : 0
        x: group.vertical ? 0 : group.width - group.activeExtent - extent
        y: group.vertical ? group.height - group.activeExtent - extent : 0
        width: group.vertical ? group.width : extent
        height: group.vertical ? extent : group.height
        opacity: group.revealHeld ? 1 : 0
        clip: true

        Behavior on extent {
            NumberAnimation {
                duration: 180
                easing.type: Easing.OutCubic
            }
        }
        Behavior on opacity {
            NumberAnimation {
                duration: 140
            }
        }

        Repeater {
            model: group.inactiveOrder

            IndicatorButton {
                required property string modelData
                required property int index
                indicator: modelData
                active: false
                x: group.vertical ? 0 : (index - group.inactiveOrder.length) * group.slot + inactiveBlock.width
                y: group.vertical ? (index - group.inactiveOrder.length) * group.slot + inactiveBlock.height : 0
                enabled: group.revealHeld
            }
        }
    }

    Repeater {
        model: group.shownActiveOrder

        IndicatorButton {
            required property string modelData
            required property int index
            indicator: modelData
            active: modelData !== "stash" || group.stashOpen
            x: group.vertical ? 0 : group.width - group.activeExtent + index * group.slot
            y: group.vertical ? group.height - group.activeExtent + index * group.slot : 0
        }
    }

    component IndicatorButton: Item {
        id: button
        required property string indicator
        required property bool active

        width: group.vertical ? group.width : group.slot
        height: group.vertical ? group.slot : group.height
        opacity: active || hit.containsMouse ? 1 : 0.48

        readonly property color ink: hit.containsMouse ? group.hoverColor : group.accent

        Rectangle {
            anchors.fill: parent
            visible: button.indicator === "stash" && group.stashOpen
            color: Qt.alpha(group.accent, 0.16)
            border.color: Qt.alpha(group.accent, 0.55)
        }
        readonly property string hint: indicator === "update" ? "Open live log" : indicator === "layout" ? "SUPER+D" : indicator === "stash" ? "SUPER+L" : ""
        readonly property string description: {
            if (indicator === "layout")
                return group.floatingMode ? "Floating Layout" : "Tiling Layout";
            if (indicator === "world")
                return "World Clock";
            if (indicator === "stash")
                return group.stashOpen ? "Close Wallpaper Stash" : "Wallpaper Stash";
            if (indicator === "update")
                return "Doty · " + group.updateStatus.phase + " · " + group.updateStatus.percent + "%";
            return group.caffeineActive ? "Caffeine: On · Allow idle lock" : "Caffeine: Off · Keep awake";
        }
        onDescriptionChanged: {
            if (indicator === "update" && hit?.containsMouse)
                group.tooltip.showFor(button, description, hint);
        }

        Behavior on opacity {
            NumberAnimation {
                duration: 140
            }
        }

        LayoutModeIcon {
            visible: button.indicator === "layout"
            anchors.centerIn: parent
            floating: group.floatingMode
            ink: button.ink
        }

        Text {
            visible: ["world", "stash", "caffeine"].includes(button.indicator)
            anchors.centerIn: parent
            text: button.indicator === "world" ? "󰇧" : button.indicator === "stash" ? "󰋩" : ""
            font.family: group.fontFamily
            font.pixelSize: 12
            color: button.ink
            renderType: Text.NativeRendering
        }

        UpdateProgressIcon {
            visible: button.indicator === "update"
            anchors.centerIn: parent
            percent: group.updateStatus.percent
            ink: button.ink
        }

        MouseArea {
            id: hit
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onEntered: group.tooltip.showFor(button, button.description, button.hint)
            onExited: group.tooltip.hideFor(button)
            onClicked: {
                group.tooltip.clearNow();
                if (button.indicator === "update")
                    group.updateStatus.openTranscript();
                else
                    group.activated(button.indicator, button);
            }
        }

        Component.onDestruction: if (group.tooltip)
            group.tooltip.hideFor(button)
    }
}
