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
    required property int stashCount
    required property color background
    property bool showCaffeine: true
    signal activated(string indicator, Item button)

    readonly property int slot: 20
    readonly property var order: ["layout", "world", "caffeine"]
    property var activeOrder: []
    readonly property var shownActiveOrder: {
        const visibleIndicators = activeOrder.filter(indicator => showCaffeine || indicator !== "caffeine");
        return updateStatus.running ? ["update"].concat(visibleIndicators) : visibleIndicators;
    }
    readonly property var inactiveOrder: order.filter(indicator => (showCaffeine || indicator !== "caffeine") && !activeOrder.includes(indicator))
    readonly property real activeExtent: shownActiveOrder.length * slot + stashIcon.extent
    readonly property real shownExtent: activeExtent + inactiveBlock.extent
    property bool revealHeld: false

    readonly property real indicatorExtent: (order.length + (updateStatus.running ? 1 : 0)) * slot + stashIcon.extent
    implicitWidth: vertical ? 22 : indicatorExtent
    implicitHeight: vertical ? indicatorExtent : slot

    function isActive(indicator) {
        if (indicator === "layout")
            return false;
        if (indicator === "world")
            return worldClockActive;
        return caffeineActive;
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

    Timer {
        id: hideDelay
        interval: 120
        onTriggered: group.revealHeld = false
    }

    Item {
        id: visibleStrip
        x: group.vertical ? 0 : group.width - group.shownExtent
        y: group.vertical ? group.height - group.shownExtent : 0
        width: group.vertical ? group.width : group.shownExtent
        height: group.vertical ? group.shownExtent : group.height

        HoverHandler {
            id: pointer
            onHoveredChanged: group.updateReveal()
        }

        Item {
            id: inactiveBlock
            property real extent: group.revealHeld ? group.inactiveOrder.length * group.slot : 0
            x: 0
            y: 0
            width: group.vertical ? parent.width : extent
            height: group.vertical ? extent : parent.height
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
                active: true
                x: group.vertical ? 0 : visibleStrip.width - group.activeExtent + index * group.slot
                y: group.vertical ? visibleStrip.height - group.activeExtent + index * group.slot : 0
            }
        }

        StashActivityIcon {
            id: stashIcon
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            count: group.stashCount
            slot: group.slot
            vertical: group.vertical
            accent: group.accent
            hoverColor: group.hoverColor
            background: group.background
            fontFamily: group.fontFamily
            onActivated: group.activated("stash", stashIcon)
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

        readonly property string hint: indicator === "update" ? "Toggle live log" : indicator === "layout" ? "SUPER+D" : ""
        readonly property string description: {
            if (indicator === "layout")
                return group.floatingMode ? "Floating Layout" : "Tiling Layout";
            if (indicator === "world")
                return "World Clock";
            if (indicator === "update")
                return "Apostrophe · " + group.updateStatus.phase + " · " + group.updateStatus.percent + "%";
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
            visible: button.indicator === "world" || button.indicator === "caffeine"
            anchors.centerIn: parent
            text: button.indicator === "world" ? "󰇧" : ""
            font.family: group.fontFamily
            font.pixelSize: button.indicator === "world" ? 13 : 12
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
                    group.updateStatus.toggleTranscript();
                else
                    group.activated(button.indicator, button);
            }
        }

        Component.onDestruction: if (group.tooltip)
            group.tooltip.hideFor(button)
    }
}
