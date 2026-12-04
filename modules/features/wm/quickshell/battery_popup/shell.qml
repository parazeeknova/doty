import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: root

    readonly property string configDir: Quickshell.env("HOME") + "/.config/quickshell/battery_popup"
    readonly property string helper: configDir + "/get_battery_status"
    readonly property var profiles: ["Quiet", "Balanced", "Performance"]
    readonly property var presets: [
        {
            key: "ac",
            name: "AC"
        },
        {
            key: "bat",
            name: "Battery"
        },
        {
            key: "low",
            name: "Low battery"
        }
    ]
    readonly property var defaults: ({
            automation_enabled: true,
            low_battery_threshold: 25,
            ac_profile: "Performance",
            bat_profile: "Balanced",
            low_profile: "Quiet"
        })
    property var settings: defaults
    property var battery: null
    property bool loaded: false
    property string error: ""
    property string commandLabel: ""
    property double powerChangedAt: 0
    property double lastReadingAt: 0
    readonly property bool keyboardLaunch: Quickshell.env("QS_KEYBOARD") === "1"
    readonly property string monitorName: Hyprland.focusedMonitor?.name ?? ""
    readonly property bool charging: battery?.on_ac === true && battery.status === "Charging"
    readonly property bool topUp: battery?.charge_mode === "top_up"
    readonly property bool limited: topUp || (battery?.charge_limit ?? 100) < 100
    readonly property string activePreset: {
        if (!battery)
            return "";
        if (battery.on_ac)
            return "ac";
        return battery.capacity < settings.low_battery_threshold ? "low" : "bat";
    }
    readonly property var fanCurves: battery?.fans ?? []
    readonly property int customFans: fanCurves.filter(fan => fan.enabled).length
    readonly property bool lowBattery: battery != null && !battery.on_ac && battery.capacity <= 15
    readonly property color muted: accentShade(0.72)
    readonly property color trackColor: accentShade(0.14)
    readonly property color selectedColor: accentShade(0.24)

    signal requestClose
    signal revealControl(Item control)

    function accentShade(alpha) {
        return Qt.rgba(theme.accent.r, theme.accent.g, theme.accent.b, alpha);
    }

    function statusText() {
        if (!battery)
            return loaded ? "Battery unavailable" : "Reading battery…";
        if (battery.holding)
            return "Holding at " + battery.charge_limit + "%";
        if (charging)
            return topUp ? "Topping up to 100%" : "Charging";
        if (battery.on_ac)
            return battery.capacity === 100 ? "Fully charged" : "Plugged in";
        return "On battery";
    }

    function duration(seconds) {
        const minutes = Math.floor(seconds / 60);
        const hours = Math.floor(minutes / 60);
        if (hours > 0)
            return hours + "h " + (minutes % 60) + "m";
        return minutes > 0 ? minutes + "m" : "<1m";
    }

    function reading(value, suffix, precision) {
        return value == null ? "—" : Number(value).toFixed(precision) + suffix;
    }

    function saveSetting(key, value) {
        settings = Object.assign({}, settings, {
            [key]: value
        });
        settingsFile.setText(JSON.stringify(settings, null, 4) + "\n");
    }

    function run(label, command) {
        if (actionProc.running)
            return;
        error = "";
        commandLabel = label;
        actionProc.command = command;
        actionProc.running = true;
    }

    function changeCharge(mode) {
        run("Charge limit", [helper, "charge", mode]);
    }

    Theme {
        id: theme
    }

    FileView {
        id: settingsFile
        path: root.configDir + "/settings.json"
        atomicWrites: true
        blockWrites: true
        watchChanges: true
        onLoaded: {
            try {
                root.settings = Object.assign({}, root.defaults, JSON.parse(text()));
            } catch (error) {
                root.error = "Could not read automation settings.";
            }
        }
        onFileChanged: reload()
        onSaveFailed: {
            root.error = "Could not save automation settings.";
            reload();
        }
    }

    IpcHandler {
        target: "battery_popup"

        function close() {
            root.requestClose();
        }
    }

    Process {
        id: statusProc
        command: [root.helper]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const next = JSON.parse(text);
                    root.lastReadingAt = Date.now();
                    if (next?.on_ac !== root.battery?.on_ac)
                        root.powerChangedAt = root.lastReadingAt;
                    root.battery = next;
                    root.loaded = true;
                } catch (error) {
                    root.loaded = true;
                    console.warn("Could not read battery status:", error);
                }
            }
        }
    }

    Process {
        id: actionProc
        stderr: StdioCollector {
            id: actionError
        }
        onExited: (code, exitStatus) => {
            if (code !== 0 || exitStatus !== 0)
                root.error = root.commandLabel + ": " + (actionError.text.trim() || "Could not apply the change.");
            statusProc.running = true;
        }
    }

    Timer {
        interval: 5000
        repeat: true
        running: true
        onTriggered: statusProc.running = true
    }

    component LabelText: Text {
        color: theme.accent
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 9
        textFormat: Text.PlainText
    }

    component PanelTip: ToolTip {
        id: tip

        font.family: "FiraCode Nerd Font"
        padding: 5
        delay: 250
        contentItem: LabelText {
            text: tip.text
        }
        background: Rectangle {
            color: theme.bg
            border.color: theme.accent
        }
    }

    component SectionTitle: LabelText {
        font.bold: true
        font.pixelSize: 10
    }

    component Divider: Rectangle {
        Layout.fillWidth: true
        implicitHeight: 1
        color: root.trackColor
    }

    component Metric: RowLayout {
        property string label
        property string value
        Layout.fillWidth: true
        spacing: 4

        LabelText {
            text: parent.label
            color: root.muted
            Layout.fillWidth: true
        }

        LabelText {
            text: parent.value
            horizontalAlignment: Text.AlignRight
        }
    }

    component PowerButton: Button {
        id: control

        font.family: "FiraCode Nerd Font"
        property bool selected: false
        property string detail: ""
        property string endMark: ""
        property bool switchStyle: false
        property bool rowStyle: false
        readonly property bool keyboardFocus: visualFocus || (root.keyboardLaunch && activeFocus)

        Layout.fillWidth: true
        padding: 4
        leftPadding: rowStyle ? 5 : 2
        rightPadding: rowStyle ? 5 : 2
        implicitHeight: 20
        hoverEnabled: true
        focusPolicy: Qt.StrongFocus
        Keys.onReturnPressed: clicked()
        Keys.onEnterPressed: clicked()
        onActiveFocusChanged: if (activeFocus)
            root.revealControl(control)

        background: Rectangle {
            color: control.down || control.selected ? root.selectedColor : control.hovered || control.rowStyle ? root.trackColor : "transparent"
            border.width: 1
            border.color: control.keyboardFocus ? theme.accent : root.trackColor
            opacity: control.enabled ? 1 : 0.45
        }

        contentItem: RowLayout {
            spacing: 4
            opacity: control.enabled ? 1 : 0.5

            LabelText {
                Layout.fillWidth: true
                text: control.text
                color: theme.accent
                horizontalAlignment: control.rowStyle ? Text.AlignLeft : Text.AlignHCenter
                elide: Text.ElideRight
            }

            LabelText {
                visible: control.detail !== ""
                text: control.detail
                color: root.muted
            }

            LabelText {
                visible: control.endMark !== ""
                Layout.preferredWidth: 10
                horizontalAlignment: Text.AlignHCenter
                text: control.endMark
                color: theme.accent
            }

            Rectangle {
                visible: control.switchStyle
                implicitWidth: 20
                implicitHeight: 11
                color: control.selected ? theme.accent : root.trackColor
                border.color: root.trackColor

                Rectangle {
                    width: 5
                    height: width
                    anchors.verticalCenter: parent.verticalCenter
                    x: control.selected ? parent.width - width - 3 : 3
                    color: control.selected ? Qt.darker(theme.accent, 3) : root.muted
                    Behavior on x {
                        NumberAnimation {
                            duration: 140
                        }
                    }
                }
            }
        }

        Accessible.name: switchStyle ? text + (selected ? ", on" : ", off") : detail ? text + ", " + detail : text
    }

    component Disclosure: PowerButton {
        property bool expanded: false
        rowStyle: true
        selected: expanded
        endMark: expanded ? "−" : "+"
        Accessible.name: text + (expanded ? ", expanded" : ", collapsed")
    }

    component ProfileRow: RowLayout {
        id: profileRow

        property string currentProfile: ""
        signal choose(string profile)

        Layout.fillWidth: true
        spacing: 4

        Repeater {
            model: root.profiles

            PowerButton {
                required property string modelData
                Layout.preferredWidth: 1
                text: modelData
                selected: profileRow.currentProfile === modelData
                onClicked: profileRow.choose(modelData)
            }
        }
    }

    component CurveLine: RowLayout {
        id: line

        property string label
        property var points
        property bool duty: false

        Layout.fillWidth: true
        spacing: 2

        LabelText {
            Layout.preferredWidth: 27
            text: line.label
            font.pixelSize: 8
            color: root.muted
        }

        Repeater {
            model: line.points

            LabelText {
                required property string modelData
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                text: {
                    const parts = modelData.split(":");
                    return line.duty ? parts[1]?.replace("%", "") ?? "—" : parts[0].replace(/[cC]$/, "");
                }
                horizontalAlignment: Text.AlignHCenter
                font.pixelSize: 8
                color: line.duty ? theme.accent : root.muted
            }
        }
    }

    component Stepper: RowLayout {
        id: stepper

        property string label
        property int value
        property int minimum: 0
        property int maximum: 100
        property int step: 5
        signal changed(int value)

        Layout.fillWidth: true
        spacing: 4

        LabelText {
            Layout.fillWidth: true
            text: stepper.label
            color: root.muted
        }

        PowerButton {
            Layout.fillWidth: false
            Layout.preferredWidth: 21
            text: "−"
            Accessible.name: "Decrease " + stepper.label
            enabled: stepper.value > stepper.minimum
            onClicked: stepper.changed(Math.max(stepper.minimum, stepper.value - stepper.step))
        }

        LabelText {
            Layout.preferredWidth: 32
            text: stepper.value + "%"
            horizontalAlignment: Text.AlignHCenter
        }

        PowerButton {
            Layout.fillWidth: false
            Layout.preferredWidth: 21
            text: "+"
            Accessible.name: "Increase " + stepper.label
            enabled: stepper.value < stepper.maximum
            onClicked: stepper.changed(Math.min(stepper.maximum, stepper.value + stepper.step))
        }
    }

    Variants {
        model: {
            const screens = Quickshell.screens;
            const active = screens.find(screen => screen.name === root.monitorName);
            return active ? [active] : screens.slice(0, 1);
        }

        delegate: Component {
            PanelWindow {
                id: win

                required property var modelData
                readonly property int endStub: 8
                readonly property int cardWidth: Math.min(260, modelData.width - 40)
                readonly property int cardHeight: Math.min(content.implicitHeight + 22, modelData.height - 46)
                property real slide: 1
                property bool closing: false
                property string openDetails: ""
                property string presetTab: "ac"
                property bool primingFocus: root.keyboardLaunch

                screen: modelData
                color: "transparent"
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top
                WlrLayershell.keyboardFocus: primingFocus ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.OnDemand
                implicitWidth: cardWidth + 1
                implicitHeight: theme.floatingMode ? cardHeight + 1 : cardHeight + 2 * endStub

                anchors {
                    left: true
                    top: true
                    bottom: !theme.floatingMode
                    right: theme.floatingMode
                }

                margins {
                    bottom: theme.floatingMode ? 0 : 2
                    top: theme.floatingMode ? 19 : 2
                    left: theme.floatingMode ? 2 : 23
                    right: theme.floatingMode ? 2 : 0
                }

                mask: Region {
                    item: cardViewport
                }

                function closePopup() {
                    if (closing)
                        return;
                    closing = true;
                    opening.stop();
                    closingAnimation.start();
                }

                Component.onCompleted: opening.start()

                Timer {
                    interval: 75
                    running: win.primingFocus
                    onTriggered: win.primingFocus = false
                }

                Connections {
                    target: root
                    function onRequestClose() {
                        win.closePopup();
                    }
                }

                NumberAnimation {
                    id: opening
                    target: win
                    property: "slide"
                    to: 0
                    duration: 180
                    easing.type: Easing.OutCubic
                }

                NumberAnimation {
                    id: closingAnimation
                    target: win
                    property: "slide"
                    to: 1
                    duration: 140
                    easing.type: Easing.InCubic
                    onFinished: Qt.quit()
                }

                HyprlandFocusGrab {
                    active: !win.closing
                    windows: [win]
                    onCleared: win.closePopup()
                }

                Bar.BarAttachment {
                    id: barAttachment
                    screenName: win.modelData.name
                }

                Repeater {
                    model: barAttachment.expanded ? 2 : 0

                    Rectangle {
                        required property int index
                        readonly property real start: theme.floatingMode ? cardViewport.x : cardViewport.y
                        readonly property real end: start + (theme.floatingMode ? cardViewport.width : cardViewport.height) - 1
                        readonly property real extent: theme.floatingMode ? win.width : win.height
                        readonly property real length: Math.max(0, index === 0 ? start + 1 : extent - end) * (1 - win.slide)
                        readonly property real offset: index === 0 ? start + 1 - length : end

                        x: theme.floatingMode ? offset : 0
                        y: theme.floatingMode ? 0 : offset
                        width: theme.floatingMode ? length : 1
                        height: theme.floatingMode ? 1 : length
                        color: theme.accent
                        opacity: 1 - win.slide
                    }
                }

                Item {
                    id: cardViewport
                    x: theme.floatingMode ? parent.width - win.cardWidth - win.endStub : 1
                    y: theme.floatingMode ? 1 : parent.height - win.cardHeight - win.endStub
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Rectangle {
                        readonly property int overlap: barAttachment.expanded ? 1 : 0
                        width: parent.width + (theme.floatingMode ? 0 : overlap)
                        height: parent.height + (theme.floatingMode ? overlap : 0)
                        x: theme.floatingMode ? 0 : -overlap - win.slide * width
                        y: theme.floatingMode ? -overlap - win.slide * height : 0
                        opacity: 1 - win.slide
                        color: theme.popupBgColor
                        border.color: theme.accent

                        FocusScope {
                            id: panelFocus
                            anchors.fill: parent
                            focus: true
                            Keys.onEscapePressed: win.closePopup()

                            Flickable {
                                id: scroll
                                anchors.fill: parent
                                anchors.margins: 1
                                clip: true
                                contentWidth: width
                                contentHeight: content.implicitHeight + 20
                                flickableDirection: Flickable.VerticalFlick
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar {
                                    policy: scroll.contentHeight > scroll.height + 1 ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
                                    padding: 0
                                    contentItem: Rectangle {
                                        implicitWidth: 3
                                        color: root.muted
                                    }
                                }

                                Connections {
                                    target: root

                                    function onRevealControl(item) {
                                        const top = item.mapToItem(scroll.contentItem, 0, 0).y;
                                        if (top < scroll.contentY)
                                            scroll.contentY = Math.max(0, top - 12);
                                        else if (top + item.height > scroll.contentY + scroll.height)
                                            scroll.contentY = Math.min(scroll.contentHeight - scroll.height, top + item.height - scroll.height + 12);
                                    }
                                }

                                ColumnLayout {
                                    id: content
                                    x: 10
                                    y: 10
                                    width: scroll.width - 20
                                    spacing: 7

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 4

                                        LabelText {
                                            text: root.charging ? "󰂄" : root.battery?.on_ac ? "󰚥" : root.lowBattery ? "󰂃" : "󰁹"
                                            font.pixelSize: 15
                                        }

                                        ColumnLayout {
                                            spacing: 2

                                            LabelText {
                                                text: "Battery"
                                                font.bold: true
                                                font.pixelSize: 11
                                            }

                                            LabelText {
                                                text: root.statusText().toUpperCase()
                                                font.pixelSize: 8
                                                font.bold: true
                                                font.letterSpacing: 0.55
                                                color: root.muted
                                            }
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                        }

                                        LabelText {
                                            text: root.reading(root.battery?.capacity, "%", 0)
                                            font.pixelSize: 16
                                            font.bold: true
                                        }
                                    }

                                    Item {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 8

                                        Rectangle {
                                            id: track
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: parent.width
                                            height: 5
                                            color: root.trackColor
                                        }

                                        Rectangle {
                                            anchors.verticalCenter: track.verticalCenter
                                            width: track.width * (root.battery?.capacity ?? 0) / 100
                                            height: track.height
                                            color: theme.accent
                                            opacity: 1
                                            Behavior on width {
                                                NumberAnimation {
                                                    duration: 280
                                                    easing.type: Easing.OutCubic
                                                }
                                            }

                                            SequentialAnimation on opacity {
                                                running: root.charging && !win.closing
                                                loops: Animation.Infinite
                                                alwaysRunToEnd: true
                                                NumberAnimation {
                                                    from: 1
                                                    to: 0.55
                                                    duration: 950
                                                    easing.type: Easing.InOutSine
                                                }
                                                NumberAnimation {
                                                    from: 0.55
                                                    to: 1
                                                    duration: 950
                                                    easing.type: Easing.InOutSine
                                                }
                                            }
                                        }

                                        Rectangle {
                                            visible: (root.battery?.charge_limit ?? 100) < 100
                                            x: track.width * (root.battery?.charge_limit ?? 100) / 100 - width / 2
                                            width: 2
                                            height: 8
                                            color: theme.accent
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 10

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 4
                                            Metric {
                                                label: "Capacity"
                                                value: root.reading(root.battery?.full_wh, " Wh", 1)
                                            }
                                            Metric {
                                                label: "Health"
                                                value: root.reading(root.battery?.health, "%", 0)
                                            }
                                            Metric {
                                                label: "Cycles"
                                                value: root.reading(root.battery?.cycles, "", 0)
                                            }
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 4
                                            Metric {
                                                label: root.charging ? (root.battery.charge_limit < 100 ? "Until limit" : "Until full") : "Time left"
                                                value: root.battery?.estimate_seconds != null ? root.duration(root.battery.estimate_seconds) : "—"
                                            }
                                            Metric {
                                                label: "Rate"
                                                value: root.charging && root.battery.power_w === 0 && root.lastReadingAt - root.powerChangedAt < 90000 ? "Settling" : root.reading(root.battery?.power_w, " W", 1)
                                            }
                                            Metric {
                                                id: sleepMetric
                                                label: "Last sleep"
                                                value: {
                                                    const sleep = root.battery?.sleep;
                                                    if (!sleep)
                                                        return "—";
                                                    if (sleep.on_ac)
                                                        return root.duration(sleep.seconds) + " · AC";
                                                    return sleep.watts != null ? root.reading(sleep.watts, " W", 1) : root.duration(sleep.seconds);
                                                }
                                                PanelTip {
                                                    parent: sleepMetric
                                                    visible: sleepHover.hovered && root.battery?.sleep != null
                                                    text: {
                                                        const sleep = root.battery?.sleep;
                                                        if (!sleep)
                                                            return "";
                                                        const parts = [root.duration(sleep.seconds), sleep.mode];
                                                        if (sleep.drain_percent != null)
                                                            parts.push(sleep.drain_percent.toFixed(1) + "% used");
                                                        if (sleep.s0ix != null)
                                                            parts.push(sleep.s0ix.toFixed(0) + "% S0ix");
                                                        return parts.join(" · ");
                                                    }
                                                }
                                                HoverHandler {
                                                    id: sleepHover
                                                }
                                            }
                                        }
                                    }

                                    LabelText {
                                        Layout.fillWidth: true
                                        visible: (root.battery?.sleep?.s0ix ?? 100) < 80
                                        font.bold: true
                                        text: "Shallow sleep · " + root.reading(root.battery?.sleep?.s0ix, "% S0ix", 0)
                                    }

                                    Divider {}

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 4

                                        SectionTitle {
                                            text: "Battery history · 24 h"
                                        }

                                        RowLayout {
                                            id: chart
                                            Layout.fillWidth: true
                                            spacing: 2

                                            Repeater {
                                                model: root.battery?.history?.hours ?? []

                                                Item {
                                                    id: bar
                                                    required property var modelData
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 28

                                                    Rectangle {
                                                        anchors.fill: parent
                                                        color: root.trackColor
                                                        opacity: historyHover.hovered ? 1 : 0.45
                                                    }

                                                    Rectangle {
                                                        visible: bar.modelData.level != null
                                                        anchors.bottom: parent.bottom
                                                        anchors.bottomMargin: 4
                                                        width: parent.width
                                                        height: Math.max(1, 23 * (bar.modelData.level ?? 0) / 100)
                                                        color: theme.accent
                                                        opacity: bar.modelData.measured ? 0.9 : 0.35
                                                    }

                                                    Rectangle {
                                                        anchors.bottom: parent.bottom
                                                        width: parent.width * bar.modelData.ac_seconds / 3600
                                                        height: 2
                                                        color: root.muted
                                                    }

                                                    HoverHandler {
                                                        id: historyHover
                                                    }
                                                    PanelTip {
                                                        parent: bar
                                                        visible: historyHover.hovered
                                                        text: {
                                                            const hour = bar.modelData;
                                                            const from = new Date(hour.start * 1000);
                                                            const to = new Date((hour.start + 3600) * 1000);
                                                            const time = Qt.formatTime(from, "h:mm AP") + " – " + Qt.formatTime(to, "h:mm AP");
                                                            if (hour.level == null)
                                                                return time + "\nNo samples";
                                                            let detail = Math.round(hour.level) + "% battery";
                                                            if (hour.observed_seconds > 0) {
                                                                detail += " · +" + hour.gained.toFixed(1) + "% / −" + hour.used.toFixed(1) + "%";
                                                                if (hour.ac_seconds > 0)
                                                                    detail += " · " + root.duration(hour.ac_seconds) + " on AC";
                                                            }
                                                            return time + "\n" + detail;
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 10
                                            Metric {
                                                label: "Screen active"
                                                value: root.battery?.history?.active_seconds == null ? "—" : root.battery.history.active_seconds === 0 ? "0m" : root.duration(root.battery.history.active_seconds)
                                            }
                                            Metric {
                                                label: "Battery used"
                                                value: root.reading(root.battery?.history?.used, "%", 1)
                                            }
                                        }
                                    }

                                    Divider {}

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 4

                                        SectionTitle {
                                            text: "Battery saver"
                                        }

                                        PowerButton {
                                            text: "Limit charging to 80%"
                                            switchStyle: true
                                            rowStyle: true
                                            selected: root.limited
                                            enabled: root.battery?.charge_limit != null && !actionProc.running
                                            detail: root.battery?.charge_limit == null ? "Unavailable" : ""
                                            onClicked: root.changeCharge(root.limited ? "full" : "limited")
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                            implicitHeight: showTopUp ? topUpButton.implicitHeight : 0
                                            visible: height > 0
                                            clip: true
                                            readonly property bool showTopUp: root.limited && root.battery?.charge_limit != null

                                            Behavior on implicitHeight {
                                                NumberAnimation {
                                                    duration: 150
                                                }
                                            }

                                            PowerButton {
                                                id: topUpButton
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                text: root.topUp ? "Cancel top-up" : "Top up once"
                                                detail: root.topUp ? "To 100%" : !root.battery?.on_ac ? "Plug in first" : root.battery.capacity === 100 ? "Already full" : "100%"
                                                rowStyle: true
                                                selected: root.topUp
                                                enabled: parent.showTopUp && !actionProc.running && (root.topUp || (root.battery?.on_ac && root.battery.capacity < 100))
                                                onClicked: root.changeCharge(root.topUp ? "limited" : "top_up")
                                            }
                                        }
                                    }

                                    Divider {}

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 4

                                        SectionTitle {
                                            text: "ASUS power profile"
                                        }

                                        ProfileRow {
                                            currentProfile: root.battery?.active_profile ?? ""
                                            enabled: !actionProc.running && currentProfile !== ""
                                            onChoose: profile => root.run("Power profile", ["asusctl", "profile", "set", profile])
                                        }

                                        Disclosure {
                                            text: "Power presets"
                                            detail: root.settings.automation_enabled ? "Auto" : "Manual"
                                            expanded: win.openDetails === "presets"
                                            onClicked: {
                                                if (!expanded)
                                                    win.presetTab = root.activePreset || "ac";
                                                win.openDetails = expanded ? "" : "presets";
                                            }
                                        }

                                        ColumnLayout {
                                            id: presetEditor

                                            readonly property string profileKey: win.presetTab + "_profile"

                                            visible: win.openDetails === "presets"
                                            Layout.fillWidth: true
                                            spacing: 4

                                            PowerButton {
                                                text: "Switch automatically"
                                                rowStyle: true
                                                switchStyle: true
                                                selected: root.settings.automation_enabled
                                                onClicked: root.saveSetting("automation_enabled", !root.settings.automation_enabled)
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 4

                                                Repeater {
                                                    model: root.presets

                                                    PowerButton {
                                                        required property var modelData
                                                        Layout.preferredWidth: 1
                                                        text: modelData.name
                                                        selected: win.presetTab === modelData.key
                                                        onClicked: win.presetTab = modelData.key
                                                    }
                                                }
                                            }

                                            LabelText {
                                                readonly property bool inUse: root.settings.automation_enabled && root.activePreset === win.presetTab
                                                text: inUse ? "Preset profile · Active" : "Preset profile"
                                                color: root.muted
                                            }

                                            ProfileRow {
                                                currentProfile: root.settings[presetEditor.profileKey]
                                                onChoose: profile => root.saveSetting(presetEditor.profileKey, profile)
                                            }

                                            Stepper {
                                                visible: win.presetTab === "low"
                                                label: "Low battery threshold"
                                                minimum: 5
                                                maximum: 95
                                                value: root.settings.low_battery_threshold
                                                onChanged: value => root.saveSetting("low_battery_threshold", value)
                                            }
                                        }

                                        Disclosure {
                                            text: "ASUS fan curves"
                                            detail: root.fanCurves.length === 0 ? "Unavailable" : root.customFans === 0 ? "Firmware" : root.customFans === root.fanCurves.length ? "Custom" : root.customFans + " custom"
                                            expanded: win.openDetails === "fans"
                                            onClicked: win.openDetails = expanded ? "" : "fans"
                                        }

                                        ColumnLayout {
                                            visible: win.openDetails === "fans"
                                            Layout.fillWidth: true
                                            spacing: 5

                                            LabelText {
                                                visible: root.fanCurves.length === 0
                                                text: "Fan curve data unavailable"
                                                color: root.muted
                                            }

                                            Repeater {
                                                model: root.fanCurves

                                                ColumnLayout {
                                                    id: fan
                                                    required property var modelData
                                                    Layout.fillWidth: true
                                                    spacing: 3

                                                    Divider {}

                                                    Metric {
                                                        label: fan.modelData.name + " fan"
                                                        value: fan.modelData.enabled ? "Custom" : "Firmware control"
                                                    }

                                                    CurveLine {
                                                        visible: fan.modelData.enabled
                                                        label: "°C"
                                                        points: fan.modelData.points
                                                    }

                                                    CurveLine {
                                                        visible: fan.modelData.enabled
                                                        label: "PWM%"
                                                        points: fan.modelData.points
                                                        duty: true
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    LabelText {
                                        visible: root.error !== ""
                                        Layout.fillWidth: true
                                        wrapMode: Text.Wrap
                                        text: root.error
                                        font.bold: true
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
