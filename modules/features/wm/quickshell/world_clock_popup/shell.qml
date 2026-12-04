pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

PanelWindow {
    id: popup

    readonly property string fontFamily: "FiraCode Nerd Font"
    readonly property real anchorPoint: Number(Quickshell.env("QS_WORLD_ANCHOR") || 0)
    readonly property string launchScreen: Quickshell.env("QS_WORLD_SCREEN") || Hyprland.focusedMonitor?.name || ""
    readonly property bool floating: systemTheme.floatingMode
    readonly property int edgeInset: 2
    readonly property int endStub: 8
    readonly property int cardWidth: Math.min(291, (screen?.width ?? 323) - 32)
    readonly property int cardHeight: Math.min(content.implicitHeight + 23, (screen?.height ?? 500) - 32)
    readonly property color background: systemTheme.bg
    readonly property color foreground: systemTheme.accent
    readonly property color dim: systemTheme.secondary
    readonly property color faint: Qt.tint(background, Qt.alpha(dim, 0.76))
    property var weather: ({})
    property string weatherZones: ""
    property var clocks: []
    property var pinnedZones: []
    readonly property var clocksByZone: {
        const index = {};
        for (const clock of clocks)
            index[clock.city.zone] = clock;
        return index;
    }
    property var matches: []
    property var frame: null
    property var queuedFrame: null
    property bool frameInFlight: false
    property string scrubZone: ""
    property real scrubFraction: 0
    property real scrubAnchor: 0
    property int scrubMinutes: 0
    property int scrubGeneration: 0
    property int submittedScrub: -1
    property bool scrubQueued: false
    readonly property bool scrubbing: scrubZone !== ""
    property string selected: ""
    readonly property var localClock: clocks.find(clock => clock.local)
    readonly property var selectedClock: clocks.find(clock => clock.city.zone === selected)
    property bool searching: false
    property bool globeOpen: false
    property bool closing: false
    property real slide: 1
    property string indicatorScreen: ""
    property string error: ""

    screen: Quickshell.screens.find(candidate => candidate.name === launchScreen) ?? Quickshell.screens[0]
    implicitWidth: cardWidth + 1
    implicitHeight: cardHeight + 1
    color: "transparent"
    anchors {
        left: true
        top: true
        right: popup.floating
        bottom: !popup.floating
    }
    margins {
        left: popup.floating ? popup.edgeInset : 23
        top: popup.floating ? 19 : popup.edgeInset
        right: popup.floating ? popup.edgeInset : 0
        bottom: popup.floating ? 0 : popup.edgeInset
    }
    exclusionMode: PanelWindow.ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.namespace: floating ? "quickshell-attached-top" : "quickshell-attached"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
    mask: Region {
        item: viewport
    }
    Component.onCompleted: {
        indicatorScreen = screen?.name || launchScreen;
        notifyBar("worldClockOpen");
        enter.start();
    }
    Component.onDestruction: notifyBar("worldClockClose")

    Theme {
        id: systemTheme
    }

    NumberAnimation {
        id: enter
        target: popup
        property: "slide"
        to: 0
        duration: 180
        easing.type: Easing.OutCubic
    }

    NumberAnimation {
        id: leave
        target: popup
        property: "slide"
        to: 1
        duration: 140
        easing.type: Easing.InCubic
        onFinished: {
            popup.notifyBar("worldClockClose");
            popup.indicatorScreen = "";
            Qt.quit();
        }
    }

    function notifyBar(method) {
        if (indicatorScreen)
            Quickshell.execDetached(["quickshell", "-c", "bar", "ipc", "call", "bar", method, indicatorScreen]);
    }

    function send(request) {
        if (backend.running)
            backend.write(JSON.stringify(request) + "\n");
    }

    function requestFrame(longitude, latitude) {
        queuedFrame = {
            op: "frame",
            longitude,
            latitude
        };
        sendFrame();
    }

    function sendFrame() {
        if (!queuedFrame || frameInFlight || !backend.running)
            return;
        frameInFlight = true;
        send(queuedFrame);
        queuedFrame = null;
    }

    function updateClocks(readings) {
        const first = !clocks.length;
        const nextZones = readings.filter(clock => !clock.local).map(clock => clock.city.zone);
        const key = nextZones.join(",");
        const zonesChanged = key !== weatherZones;
        clocks = readings;
        if (zonesChanged) {
            weatherZones = key;
            pinnedZones = nextZones;
            weatherDelay.restart();
        }
        if (!clocksByZone[selected])
            selected = clocks[0]?.city.zone ?? "";
        if (first && clocks.length)
            globe.centerOn(clocks[0].city, true);
        if (first || zonesChanged)
            requestFrame(globe.longitude, globe.latitude);
    }

    function beginScrub(zone, fraction) {
        scrubHold.stop();
        scrubGeneration++;
        scrubZone = zone;
        scrubAnchor = Math.floor(Date.now() / 1000);
        moveScrub(fraction);
        sendScrub();
    }

    function moveScrub(fraction) {
        scrubFraction = fraction;
        scrubQueued = true;
        if (!scrubDelay.running)
            scrubDelay.start();
    }

    function sendScrub() {
        if (!scrubbing || !scrubQueued || submittedScrub >= 0 || !backend.running)
            return;
        scrubQueued = false;
        submittedScrub = scrubGeneration;
        send({
            op: "scrub",
            zone: scrubZone,
            fraction: scrubFraction,
            anchor: scrubAnchor
        });
    }

    function resetScrub() {
        if (!scrubbing)
            return;
        scrubHold.stop();
        scrubDelay.stop();
        scrubGeneration++;
        scrubQueued = false;
        scrubZone = "";
        scrubMinutes = 0;
        send({
            op: "refresh"
        });
    }

    function closePopup() {
        if (closing)
            return;
        closing = true;
        enter.stop();
        leave.start();
    }

    function startSearch() {
        resetScrub();
        globeOpen = false;
        searching = true;
        query.text = "";
        query.forceActiveFocus();
        send({
            op: "search",
            query: ""
        });
    }

    function endSearch() {
        searching = false;
        card.forceActiveFocus();
    }

    function choose(clock) {
        resetScrub();
        globeOpen = true;
        selected = clock.city.zone;
        globe.centerOn(clock.city);
    }

    function add(city) {
        selected = city.zone;
        globe.centerOn(city);
        send({
            op: "add",
            zone: city.zone
        });
        endSearch();
    }

    IpcHandler {
        target: "world_clock_popup"
        function close(): void {
            popup.closePopup();
        }
    }

    Process {
        id: backend
        command: [Qt.resolvedUrl("world_clock").toString().replace(/^file:\/\//, "")]
        stdinEnabled: true
        running: true
        onExited: (code, status) => {
            if (!popup.closing)
                popup.error = "World clock unavailable";
        }

        stdout: SplitParser {
            onRead: line => {
                try {
                    const message = JSON.parse(line);
                    if (message.kind === "clocks") {
                        popup.error = "";
                        if (!popup.scrubbing)
                            popup.updateClocks(message.data);
                    } else if (message.kind === "preview") {
                        const accept = popup.scrubbing && popup.submittedScrub === popup.scrubGeneration;
                        popup.submittedScrub = -1;
                        if (accept) {
                            popup.scrubMinutes = message.data.minutes;
                            popup.updateClocks(message.data.clocks);
                        }
                        if (popup.scrubQueued && !scrubDelay.running)
                            scrubDelay.start();
                    } else if (message.kind === "matches") {
                        popup.matches = message.data;
                        cityList.currentIndex = popup.matches.length ? 0 : -1;
                    } else if (message.kind === "frame") {
                        popup.frame = message.data;
                        popup.frameInFlight = false;
                        popup.sendFrame();
                    } else if (message.kind === "error") {
                        popup.error = message.data;
                    }
                } catch (error) {
                    console.warn("World clock response: " + error);
                }
            }
        }
    }

    Timer {
        id: scrubDelay
        interval: 32
        onTriggered: popup.sendScrub()
    }
    Timer {
        id: scrubHold
        interval: 2500
        onTriggered: popup.resetScrub()
    }

    Process {
        id: weatherProc
        command: [backend.command[0], "--weather"]

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    popup.weather = JSON.parse(text);
                } catch (_) {}
            }
        }
    }

    Timer {
        id: weatherDelay
        interval: 180
        onTriggered: {
            if (weatherProc.running)
                restart();
            else
                weatherProc.running = true;
        }
    }

    Timer {
        interval: 900000
        running: true
        repeat: true
        onTriggered: weatherDelay.restart()
    }

    Timer {
        interval: 15000
        running: true
        repeat: true
        onTriggered: if (!popup.scrubbing)
            popup.send({
                op: "refresh"
            })
    }

    HyprlandFocusGrab {
        active: !popup.closing
        windows: [popup]
        onCleared: popup.closePopup()
    }

    Bar.BarAttachment {
        id: barAttachment
        screenName: popup.screen?.name ?? ""
    }

    Repeater {
        model: barAttachment.expanded ? 2 : 0

        Rectangle {
            required property int index
            readonly property real start: popup.floating ? viewport.x : viewport.y
            readonly property real end: start + (popup.floating ? viewport.width : viewport.height) - 1
            readonly property real extent: popup.floating ? popup.width : popup.height
            readonly property real length: Math.max(0, index === 0 ? start + 1 : extent - end) * (1 - popup.slide)
            readonly property real offset: index === 0 ? start + 1 - length : end

            x: popup.floating ? offset : 0
            y: popup.floating ? 0 : offset
            width: popup.floating ? length : 1
            height: popup.floating ? 1 : length
            color: systemTheme.accent
            opacity: 1 - popup.slide
        }
    }

    Item {
        id: viewport
        readonly property int axisExtent: popup.floating ? popup.width : popup.height
        readonly property int cardExtent: popup.floating ? width : height
        readonly property real center: popup.anchorPoint > 0 ? popup.anchorPoint - popup.edgeInset : axisExtent / 2
        readonly property int position: Math.round(Math.max(popup.endStub, Math.min(axisExtent - cardExtent - popup.endStub, center - cardExtent / 2)))

        x: popup.floating ? position : 1
        y: popup.floating ? 1 : position
        width: popup.cardWidth
        height: popup.cardHeight
        clip: true

        Rectangle {
            id: card
            readonly property int overlap: barAttachment.expanded ? 1 : 0
            width: parent.width + (popup.floating ? 0 : overlap)
            height: parent.height + (popup.floating ? overlap : 0)
            x: popup.floating ? 0 : -overlap - popup.slide * width
            y: popup.floating ? -overlap - popup.slide * height : 0
            opacity: 1 - popup.slide
            color: systemTheme.popupBgColor
            border.width: 1
            border.color: systemTheme.accent
            focus: true
            Component.onCompleted: forceActiveFocus()
            Keys.onEscapePressed: {
                if (popup.searching)
                    popup.endSearch();
                else if (popup.globeOpen)
                    popup.globeOpen = false;
                else if (popup.scrubbing)
                    popup.resetScrub();
                else
                    popup.closePopup();
            }

            ColumnLayout {
                id: content
                anchors.fill: parent
                anchors.leftMargin: 5
                anchors.rightMargin: 10
                anchors.topMargin: 9
                anchors.bottomMargin: 14
                spacing: 0

                HeroTitle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 52
                    Layout.bottomMargin: 9
                    caption: popup.localClock ? "It's " + popup.localClock.time + " here" + (popup.scrubMinutes ? "  " + (popup.scrubMinutes > 0 ? "+" : "") + popup.scrubMinutes + "m" : "") : ""
                    fontFamily: popup.fontFamily
                    frame: popup.frame
                    foreground: popup.foreground
                    dim: popup.scrubbing ? popup.foreground : popup.faint
                    background: popup.background
                    expanded: popup.globeOpen
                    onGlobeClicked: {
                        if (popup.searching)
                            popup.endSearch();
                        popup.resetScrub();
                        popup.globeOpen = !popup.globeOpen;
                    }
                }

                WorldGlobe {
                    id: globe
                    Layout.alignment: Qt.AlignHCenter
                    Layout.preferredWidth: 182
                    Layout.preferredHeight: 182
                    visible: popup.globeOpen
                    frame: popup.frame
                    selected: popup.selected
                    accent: popup.foreground
                    ocean: popup.background
                    onViewChanged: (longitude, latitude) => popup.requestFrame(longitude, latitude)
                    onChosen: zone => {
                        const clock = popup.clocks.find(item => item.city.zone === zone);
                        if (clock)
                            popup.choose(clock);
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 25
                    visible: popup.searching
                    color: popup.background
                    border.color: Qt.alpha(popup.foreground, 0.55)

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !query.text
                        text: "Find a city or time zone"
                        font.family: popup.fontFamily
                        font.pixelSize: 10
                        color: popup.dim
                    }

                    TextInput {
                        id: query
                        anchors.fill: parent
                        anchors.leftMargin: 6
                        anchors.rightMargin: 6
                        verticalAlignment: TextInput.AlignVCenter
                        font.family: popup.fontFamily
                        font.pixelSize: 10
                        color: popup.foreground
                        selectByMouse: true
                        clip: true
                        onTextEdited: popup.send({
                            op: "search",
                            query: text
                        })
                        Keys.onDownPressed: if (cityList.count)
                            cityList.currentIndex = (cityList.currentIndex + 1) % cityList.count
                        Keys.onUpPressed: if (cityList.count)
                            cityList.currentIndex = (cityList.currentIndex + cityList.count - 1) % cityList.count
                        Keys.onReturnPressed: if (popup.matches[cityList.currentIndex])
                            popup.add(popup.matches[cityList.currentIndex])
                        Keys.onEscapePressed: popup.endSearch()
                    }
                }

                Text {
                    Layout.alignment: Qt.AlignHCenter
                    visible: popup.globeOpen && Boolean(popup.selectedClock)
                    text: popup.selectedClock ? popup.selectedClock.city.label + "  ·  " + popup.selectedClock.time : ""
                    textFormat: Text.PlainText
                    color: popup.foreground
                    font.family: popup.fontFamily
                    font.pixelSize: 11
                }

                ListView {
                    id: clocksList
                    readonly property int visibleCards: Math.min(count, 4)
                    visible: !popup.searching && !popup.globeOpen && count > 0
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: visibleCards * 65 + Math.max(0, visibleCards - 1) * spacing
                    model: popup.pinnedZones
                    spacing: 5
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    interactive: contentHeight > height
                    ScrollBar.vertical: ScrollBar {
                        width: 4
                        policy: ScrollBar.AsNeeded
                    }

                    delegate: CityCard {
                        required property string modelData
                        width: clocksList.width
                        height: implicitHeight
                        clock: popup.clocksByZone[modelData]
                        weather: popup.weather[modelData]
                        background: popup.background
                        foreground: popup.foreground
                        dim: popup.dim
                        faint: popup.faint
                        sunColor: systemTheme.tertiary
                        scrubbing: popup.scrubbing
                        fontFamily: popup.fontFamily
                        onChosen: {
                            if (clock)
                                popup.choose(clock);
                        }
                        onRemoveRequested: {
                            popup.resetScrub();
                            popup.send({
                                op: "remove",
                                zone: modelData
                            });
                        }
                        onScrubStarted: fraction => popup.beginScrub(modelData, fraction)
                        onScrubMoved: fraction => popup.moveScrub(fraction)
                        onScrubFinished: scrubHold.restart()
                    }
                }

                ListView {
                    id: cityList
                    visible: popup.searching && count > 0
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredHeight: count * 30
                    model: popup.matches
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    delegate: Rectangle {
                        id: result
                        required property var modelData
                        required property int index
                        width: cityList.width
                        height: 30
                        color: Qt.alpha(popup.foreground, ListView.isCurrentItem ? 0.12 : 0)

                        ColumnLayout {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.margins: 6
                            spacing: 0

                            Text {
                                Layout.fillWidth: true
                                text: result.modelData.label
                                color: popup.foreground
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                font.family: popup.fontFamily
                                font.pixelSize: 11
                            }

                            Text {
                                Layout.fillWidth: true
                                text: result.modelData.zone
                                color: popup.dim
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                font.family: popup.fontFamily
                                font.pixelSize: 9
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: cityList.currentIndex = result.index
                            onClicked: popup.add(result.modelData)
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 29
                    Layout.topMargin: 11
                    color: footerMouse.containsMouse ? Qt.alpha(popup.foreground, 0.08) : "transparent"
                    border.color: Qt.alpha(popup.foreground, footerMouse.containsMouse ? 0.7 : 0.32)

                    Text {
                        anchors.centerIn: parent
                        text: popup.searching ? "Cancel" : popup.globeOpen ? "City clocks" : "+  Add a city"
                        color: footerMouse.containsMouse ? popup.foreground : popup.dim
                        font.family: popup.fontFamily
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                    }

                    MouseArea {
                        id: footerMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (popup.searching)
                                popup.endSearch();
                            else if (popup.globeOpen)
                                popup.globeOpen = false;
                            else
                                popup.startSearch();
                        }
                    }
                }

                Text {
                    Layout.fillWidth: true
                    visible: text.length > 0
                    text: popup.error || (popup.searching && !popup.matches.length ? "No matching cities" : "")
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    color: popup.error ? systemTheme.error : popup.dim
                    font.family: popup.fontFamily
                    font.pixelSize: 10
                }
            }
        }
    }
}
