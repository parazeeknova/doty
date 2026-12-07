import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "connectivity" as Panel
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    readonly property string audioHelper: homeDir + "/.config/quickshell/volume_popup/get_audio_status"
    readonly property string launchPage: Quickshell.env("QS_AUDIO_PAGE")
    readonly property var pageSections: ({
            mixer: 1,
            devices: 3,
            profiles: 6,
            microphone: 2
        })
    signal focusPage(int section)

    function openPage(page: string): void {
        const section = pageSections[page];
        if (section === undefined)
            return;
        if (page === "devices")
            devicesDropdownOpen = true;
        else if (page === "profiles")
            profilesOpen = true;
        else if (page === "microphone")
            enhancersOpen = true;
        focusPage(section);
    }

    property bool confirmAudioRestart: false
    property string audioActionStatus: ""
    readonly property bool canCycleOutput: sinks.filter(sink => sink.available).length > 1
    readonly property var headerActions: {
        const actions = [];
        if (canCycleOutput)
            actions.push("output");
        if (mediaSources.length > 1)
            actions.push("media");
        actions.push("restart");
        return actions;
    }
    // Audio state properties
    property var defaultSink: null
    property string audioMetadataName: "apos-audio"
    property var outputProfiles: ({})
    property var profileChoices: [
        {
            id: "dynamic",
            label: "Dynamic"
        },
        {
            id: "movie",
            label: "Movies"
        },
        {
            id: "music",
            label: "Music"
        },
        {
            id: "game",
            label: "Gaming"
        },
        {
            id: "voice",
            label: "Voice"
        }
    ]
    property bool profilesOpen: true
    property bool enhancersOpen: true
    property bool uiStateLoaded: false
    onDevicesDropdownOpenChanged: saveUiState()
    onProfilesOpenChanged: saveUiState()
    onEnhancersOpenChanged: saveUiState()
    property var micDsp: ({
            "denoise": "off",
            "voice": false,
            "aec": false,
            "sidetone": false,
            "auto_active": false
        })
    property var enhancerChoices: ({
            "autoeq": [
                {
                    "id": "off",
                    "label": "Off"
                },
                {
                    "id": "harman",
                    "label": "Harman"
                },
                {
                    "id": "iem",
                    "label": "IEM"
                },
                {
                    "id": "clarity",
                    "label": "Clarity"
                }
            ],
            "stage": [
                {
                    "id": "studio",
                    "label": "Studio"
                },
                {
                    "id": "cinema",
                    "label": "Cinema"
                }
            ]
        })
    readonly property var micDenoiseChoices: [
        {
            id: "off",
            label: "Off"
        },
        {
            id: "rnnoise",
            label: "RNN"
        },
        {
            id: "deepfilter",
            label: "Deep"
        }
    ]
    readonly property var loudnessChoices: [
        {
            id: "off",
            label: "Off"
        },
        {
            id: "contour",
            label: "Dynamic"
        },
        {
            id: "night",
            label: "Night"
        }
    ]
    readonly property var surroundModeChoices: [
        {
            id: "auto",
            label: "Auto"
        },
        {
            id: "on",
            label: "Always"
        },
        {
            id: "off",
            label: "Off"
        }
    ]
    readonly property var outputProfile: defaultSink ? outputProfiles[defaultSink.name] || null : null
    readonly property bool isBluetoothOutput: outputProfile?.route === "bluetooth"
    readonly property bool isSpeakerOutput: outputProfile?.route === "speaker"
    readonly property string activeOverdrive: outputProfile?.overdrive || "off"
    readonly property var overdriveChoices: [
        {
            id: "off",
            label: "Off",
            detail: "100%"
        },
        {
            id: "25",
            label: "+25%",
            detail: "125%"
        },
        {
            id: "50",
            label: "+50%",
            detail: "150%"
        }
    ]
    readonly property int maxOutputSliderPct: outputProfile === null ? 125 : 100
    readonly property var profileMeta: ({
            "dynamic": {
                icon: "󰚩",
                hint: "Adaptive tuning"
            },
            "movie": {
                icon: "󰎁",
                hint: "Cinema stage"
            },
            "music": {
                icon: "󰎆",
                hint: "Balanced stereo"
            },
            "game": {
                icon: "󰊴",
                hint: "Spatial cues"
            },
            "voice": {
                icon: "󰍬",
                hint: "Speech clarity"
            }
        })
    readonly property string activeRouteLabel: {
        if (!outputProfile)
            return "";
        if (outputProfile.route === "bluetooth")
            return "󰂰 Bluetooth";
        if (outputProfile.route === "aux")
            return "󰋋 3.5mm AUX";
        if (outputProfile.route === "usb")
            return "󰕾 USB Audio";
        return "󰓃 Speakers";
    }
    readonly property string activeProfileSummary: {
        if (!outputProfile)
            return "";
        let base = "";
        if (outputProfile.route === "bluetooth") {
            base = "Bluetooth Hi-Res · Peak limiter";
        } else if (outputProfile.route === "speaker") {
            if (outputProfile.profile === "voice")
                base = "Dolby DAX3 · Dialog + 7-band limiter";
            else if (outputProfile.profile === "movie" || outputProfile.profile === "game")
                base = "Dolby DAX3 · Virtual Bass + Leveler";
            else
                base = "Dolby DAX3 · Virtual Bass + 7-band limiter";
        } else {
            if (outputProfile.profile === "voice")
                base = "Dolby DAX3 · Dialog boost +4dB";
            else if (outputProfile.profile === "movie" || outputProfile.profile === "game")
                base = "Dolby DAX3 · Virtualizer + Leveler +4dB";
            else
                base = "Dolby DAX3 · Autogain +4dB";
        }
        const fx = [];
        if (outputProfile.auto_reason && outputProfile.auto_reason !== "")
            fx.push("Auto:" + outputProfile.auto_reason);
        if (outputProfile.crossfeed)
            fx.push("BS2B");
        if (outputProfile.autoeq && outputProfile.autoeq !== "off")
            fx.push(outputProfile.autoeq);
        if (outputProfile.loudness === "contour")
            fx.push("DynEQ " + (outputProfile.loudness_db !== undefined ? outputProfile.loudness_db : -12) + "dB");
        else if (outputProfile.loudness && outputProfile.loudness !== "off")
            fx.push(outputProfile.loudness);
        if (outputProfile.surround)
            fx.push(outputProfile.surround_mode === "on" ? "Surround+" : "Surround");
        return fx.length > 0 ? base + " · " + fx.join(" · ") : base;
    }
    readonly property string activeProfileLabel: {
        if (!outputProfile)
            return "";
        const choice = profileChoices.find(item => item.id === outputProfile.profile);
        return choice ? choice.label : "";
    }
    property var defaultSource: null
    property var sinks: []
    property var sources: []
    property var apps: []
    property var diagnostics: {
        "pipewire_version": "Running",
        "sample_rate": "48kHz",
        "output_desc": "Default"
    }
    property bool devicesDropdownOpen: false
    property var media: null
    property var mediaSources: []
    property string currentMediaSource: ""
    // Media source switch animation state
    property bool mediaSwitching: false
    property real mediaFade: 1
    property real mediaSlide: 0
    property int mediaSwitchToken: 0
    // Pending volume changes for throttling
    property int pendingOutVol: -1
    property int pendingInVol: -1
    property var pendingAppVols: ({})
    property int lastActiveSection: 0
    property int lastActiveSubIndex: 0
    property bool isKeyboardTriggered: Quickshell.env("QS_KEYBOARD") === "1"

    signal requestClose

    function toggleMute(microphone) {
        if (microphone ? !root.defaultSource : !root.defaultSink)
            return;
        Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "volume", microphone ? "mic-mute" : "mute"]);
    }

    function selectSoundProfile(profile) {
        if (!outputProfile || outputProfile.profile === profile)
            return;
        sendDspRequest("profile", outputProfile.route + ":" + profile);
    }

    function setOverdrive(tier) {
        if (!outputProfile || activeOverdrive === tier)
            return;
        sendDspRequest("overdrive", tier);
    }

    function sendDspRequest(kind, value) {
        if (!defaultSink || dspWrite.running)
            return false;
        root.audioActionStatus = "";
        dspWrite.command = ["pw-metadata", "-n", root.audioMetadataName, "0", "request-" + kind + "." + defaultSink.name, value, "Spa:String"];
        dspWrite.running = true;
        return true;
    }

    function sendEnhancerRequest(kind, value) {
        return sendDspRequest("enhancer", kind + ":" + value);
    }

    function sendMicRequest(kind, value) {
        if (dspWrite.running)
            return false;
        root.audioActionStatus = "";
        dspWrite.command = ["pw-metadata", "-n", root.audioMetadataName, "0", "request-mic.global", kind + ":" + value, "Spa:String"];
        dspWrite.running = true;
        return true;
    }

    component OptionChip: Rectangle {
        id: chip
        required property string label
        required property bool selected
        property bool focused: false
        property int chipWidth: 36
        signal clicked

        implicitWidth: Math.max(chipWidth, chipLabel.implicitWidth + 10)
        implicitHeight: 16
        radius: 0
        color: focused ? "#30d5c4a1" : (selected ? Panel.Colors.highlight : (chipMouse.containsMouse ? Panel.Colors.line : "transparent"))
        border.width: 1
        border.color: selected ? theme.accent : Panel.Colors.line

        Text {
            id: chipLabel
            anchors.centerIn: parent
            text: chip.label
            color: theme.accent
            opacity: chip.selected ? 1 : 0.72
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 8
            font.bold: chip.selected
            renderType: Text.NativeRendering
        }

        MouseArea {
            id: chipMouse
            anchors.fill: parent
            hoverEnabled: true
            enabled: !dspWrite.running
            onClicked: chip.clicked()
        }
    }

    function runAudioAction(label, args) {
        if (audioAction.running)
            return;
        confirmAudioRestart = false;
        audioActionStatus = label;
        audioAction.command = [audioHelper, ...args];
        audioAction.running = true;
    }

    function triggerHeaderAction(action) {
        if (audioAction.running)
            return;
        if (action === "output")
            runAudioAction("Switching output…", ["--cycle-output"]);
        else if (action === "media")
            switchMediaSource();
        else if (action === "restart") {
            if (confirmAudioRestart)
                runAudioAction("Restarting audio…", ["--restart"]);
            else {
                confirmAudioRestart = true;
                restartConfirmation.restart();
            }
        }
    }

    component HeaderAction: Panel.Control {
        id: button
        required property string description
        implicitWidth: 21
        focusPolicy: Qt.NoFocus
        Accessible.name: description

        ToolTip {
            visible: button.hovered
            delay: 450
            font.family: "FiraCode Nerd Font"
            contentItem: Panel.Caption {
                text: button.description
            }
            background: Rectangle {
                color: Panel.Colors.popupBgColor
                border.color: Panel.Colors.accent
            }
        }
    }

    function formatTime(secs) {
        if (isNaN(secs) || secs < 0)
            return "0:00";

        var m = Math.floor(secs / 60);
        var s = Math.floor(secs % 60);
        return m + ":" + (s < 10 ? "0" : "") + s;
    }

    function currentMediaSourceIndex() {
        for (var i = 0; i < root.mediaSources.length; i++) {
            if (root.mediaSources[i].name === root.currentMediaSource)
                return i;
        }
        return -1;
    }

    function switchMediaSource() {
        if (root.mediaSwitching || root.mediaSources.length <= 1)
            return;

        root.mediaSwitching = true;
        switchMediaAnim.start();
    }

    function applyMediaSourceSwitch() {
        if (root.mediaSources.length === 0)
            return;

        var idx = root.currentMediaSourceIndex();
        var nextIdx = (idx + 1) % root.mediaSources.length;
        var nextName = root.mediaSources[nextIdx].name;
        // Persist the selection so OSD and next reads agree.
        // Escape any single quotes in the name to keep the shell call safe.
        var escaped = nextName.replace(/'/g, "'\\''");
        currentMediaWriteProc.command = ["sh", "-c", "printf '%s' '" + escaped + "' > /tmp/quickshell_current_media_player"];
        currentMediaWriteProc.running = false;
        currentMediaWriteProc.running = true;
        // Refresh so media/cover reflect the new source
        root.mediaSwitchToken = root.mediaSwitchToken + 1;
    }

    function saveFocusState(sec, sub) {
        lastActiveSection = sec;
        lastActiveSubIndex = sub;
        saveUiState();
    }

    function saveUiState() {
        if (!uiStateLoaded)
            return;
        var state = {
            "activeSection": root.lastActiveSection,
            "activeSubIndex": root.lastActiveSubIndex,
            "devicesDropdownOpen": root.devicesDropdownOpen,
            "profilesOpen": root.profilesOpen,
            "enhancersOpen": root.enhancersOpen
        };
        var stateStr = JSON.stringify(state);
        saveFocusProc.command = ["sh", "-c", "mkdir -p " + root.homeDir + "/.cache && printf '%s\\n' '" + stateStr + "' > " + root.homeDir + "/.cache/quickshell_volume_focus.json"];
        saveFocusProc.running = false;
        saveFocusProc.running = true;
    }

    Component.onCompleted: {
        checkStatusProc.running = true;
        focusStateFile.reload();
    }

    Process {
        id: saveFocusProc

        running: false
    }

    FileView {
        id: focusStateFile

        path: "file://" + root.homeDir + "/.cache/quickshell_volume_focus.json"
        watchChanges: false
        onLoadFailed: {
            root.uiStateLoaded = true;
            root.openPage(root.launchPage);
        }
        onLoaded: {
            try {
                var raw = focusStateFile.text().trim();
                if (raw !== "") {
                    var parsed = JSON.parse(raw);
                    if (parsed.activeSection !== undefined)
                        root.lastActiveSection = parsed.activeSection;

                    if (parsed.activeSubIndex !== undefined)
                        root.lastActiveSubIndex = parsed.activeSubIndex;

                    if (typeof parsed.devicesDropdownOpen === "boolean")
                        root.devicesDropdownOpen = parsed.devicesDropdownOpen;

                    if (typeof parsed.profilesOpen === "boolean")
                        root.profilesOpen = parsed.profilesOpen;

                    if (typeof parsed.enhancersOpen === "boolean")
                        root.enhancersOpen = parsed.enhancersOpen;
                }
            } catch (e) {
                console.log("Failed to parse volume focus state: " + e);
            }
            root.uiStateLoaded = true;
            root.openPage(root.launchPage);
        }
    }

    Theme {
        id: theme
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        function openPage(page: string): void {
            root.openPage(page);
        }

        target: "volume_popup"
    }

    // Timer to apply volume updates at most once every 50ms (prevents process spawning bottleneck)
    Timer {
        id: volumeApplyTimer

        interval: 50
        repeat: true
        running: true
        onTriggered: {
            if (pendingOutVol !== -1 && root.defaultSink) {
                var pwPct = pendingOutVol <= 0 ? 0 : (pendingOutVol > 100 ? pendingOutVol : Math.round(Math.pow(pendingOutVol / 100, 1.6 / 3.0) * 100));
                Quickshell.execDetached(["pactl", "set-sink-volume", String(root.defaultSink.index), pwPct + "%"]);
                // Trigger OSD
                Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "show", "volume " + pendingOutVol + "%", "info", "1200"]);
                pendingOutVol = -1;
            }
            if (pendingInVol !== -1 && root.defaultSource) {
                Quickshell.execDetached(["pactl", "set-source-volume", String(root.defaultSource.index), pendingInVol + "%"]);
                // Trigger OSD
                Quickshell.execDetached([root.homeDir + "/.config/quickshell/osd/bin/osdctl", "show", "mic " + pendingInVol + "%", "info", "1200"]);
                pendingInVol = -1;
            }
            var appKeys = Object.keys(pendingAppVols);
            if (appKeys.length > 0) {
                for (var i = 0; i < appKeys.length; i++) {
                    var index = appKeys[i];
                    var pct = pendingAppVols[index];
                    Quickshell.execDetached(["pactl", "set-sink-input-volume", String(index), pct + "%"]);
                }
                pendingAppVols = {};
            }
        }
    }

    // Process to run the Rust helper
    Process {
        id: checkStatusProc

        command: [root.audioHelper]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    root.defaultSink = data.default_sink;
                    root.defaultSource = data.default_source;
                    root.sinks = data.sinks || [];
                    root.sources = data.sources || [];
                    root.apps = data.apps || [];
                    root.diagnostics = data.diagnostics || {};
                    root.media = data.media || null;
                    root.mediaSources = data.media_sources || [];
                    root.currentMediaSource = data.current_media_source || "";
                    if (!dspRead.running)
                        dspRead.running = true;
                } catch (e) {
                    console.log("Failed to parse: " + e);
                }
            }
        }
    }

    Process {
        id: dspRead
        command: ["sh", "-c", "metadata=$(pw-metadata -n apos-audio); case \"$metadata\" in 'Found \"apos-audio\" metadata '*) printf '%s\\n' \"$metadata\" ;; *) exec pw-metadata -n doty-audio ;; esac"]

        stdout: StdioCollector {
            onStreamFinished: {
                const metadata = this.text.match(/^Found "(apos-audio|doty-audio)" metadata (\d+)$/m);
                const currentMetadataId = metadata?.[2] || "";
                // The monitor stays bound to the old object after a WirePlumber restart.
                if (metadata && metadata[1] !== root.audioMetadataName) {
                    dspSubscribe.running = false;
                    root.audioMetadataName = metadata[1];
                } else if (dspSubscribe.boundMetadataId !== "" && currentMetadataId !== dspSubscribe.boundMetadataId) {
                    dspSubscribe.running = false;
                }
                const profiles = {};
                let choices = [];
                let enhancers = null;
                let mic = null;
                for (const line of this.text.split("\n")) {
                    const entry = line.match(/key:'(choices|enhancer-choices|mic|active\.[^']+)' value:'(.*)' type:'Spa:String:JSON'/);
                    if (!entry)
                        continue;
                    try {
                        const value = JSON.parse(entry[2]);
                        if (entry[1] === "choices")
                            choices = value;
                        else if (entry[1] === "enhancer-choices")
                            enhancers = value;
                        else if (entry[1] === "mic")
                            mic = value;
                        else
                            profiles[entry[1].slice(7)] = value;
                    } catch (error) {
                        console.warn("Could not read audio profile: " + error);
                    }
                }
                if (choices.length > 0)
                    root.profileChoices = choices;
                if (enhancers)
                    root.enhancerChoices = enhancers;
                if (mic)
                    root.micDsp = mic;
                root.outputProfiles = profiles;
            }
        }
    }

    Process {
        id: dspWrite
        onExited: (code, status) => {
            if (code !== 0 || status !== 0)
                root.audioActionStatus = "Could not change the sound profile.";
            profileRefresh.restart();
        }
    }

    Process {
        id: dspSubscribe
        property string boundMetadataId: ""
        command: ["pw-metadata", "-m", "-n", root.audioMetadataName]
        running: true
        onExited: {
            boundMetadataId = "";
            profileRefresh.restart();
            restartDspSubscription.restart();
        }

        stdout: SplitParser {
            onRead: line => {
                const bound = line.match(/^Found "(?:apos-audio|doty-audio)" metadata (\d+)$/);
                if (bound)
                    dspSubscribe.boundMetadataId = bound[1];
                if (/key:'(choices|enhancer-choices|mic|active\.[^']+)'/.test(line))
                    profileRefresh.restart();
            }
        }
    }

    Timer {
        id: restartDspSubscription
        interval: 500
        onTriggered: dspSubscribe.running = true
    }

    Timer {
        id: profileRefresh
        interval: 150
        onTriggered: {
            if (dspRead.running)
                restart();
            else
                dspRead.running = true;
        }
    }

    Process {
        id: audioAction

        stderr: StdioCollector {
            id: audioError
        }

        onExited: (code, status) => {
            root.audioActionStatus = code === 0 && status === 0 ? "" : (audioError.text.trim() || "Could not complete the audio action.");
            mediaRefreshTimer.restart();
            if (!pactlSubscribe.running)
                restartSubscription.restart();
        }
    }

    Timer {
        id: restartConfirmation
        interval: 3000
        onTriggered: root.confirmAudioRestart = false
    }

    Timer {
        id: restartSubscription
        interval: 500
        onTriggered: pactlSubscribe.running = true
    }

    // Process used to persist the user's current media-source selection
    Process {
        id: currentMediaWriteProc

        running: false
        onExited: mediaRefreshTimer.restart()
    }

    // Elegant media-source switch animation. Fades the media widget out + slides
    // it up, swaps the active source, then fades it back in from below.
    SequentialAnimation {
        id: switchMediaAnim

        // Fade + slide out
        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "mediaFade"
                from: 1
                to: 0
                duration: 140
                easing.type: Easing.OutCubic
            }

            NumberAnimation {
                target: root
                property: "mediaSlide"
                from: 0
                to: -8
                duration: 140
                easing.type: Easing.OutCubic
            }
        }

        // Swap data while hidden
        ScriptAction {
            script: root.applyMediaSourceSwitch()
        }

        // Snap slide position to the opposite side so we can animate back in
        PropertyAction {
            target: root
            property: "mediaSlide"
            value: 8
        }

        // Fade + slide in
        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "mediaFade"
                from: 0
                to: 1
                duration: 240
                easing.type: Easing.OutCubic
            }

            NumberAnimation {
                target: root
                property: "mediaSlide"
                from: 8
                to: 0
                duration: 240
                easing.type: Easing.OutCubic
            }
        }

        ScriptAction {
            script: root.mediaSwitching = false
        }
    }

    // Timer to wait for D-Bus status updates after player actions
    Timer {
        id: mediaRefreshTimer

        interval: 250
        repeat: false
        running: false
        onTriggered: {
            checkStatusProc.running = false;
            checkStatusProc.running = true;
        }
    }

    // Timer to smoothly advance media position locally while playing
    Timer {
        id: mediaPositionTimer

        interval: 500
        repeat: true
        running: root.media && root.media.status === "Playing"
        onTriggered: {
            if (root.media) {
                var newPos = root.media.position + 0.5;
                if (root.media.length > 0 && newPos > root.media.length)
                    newPos = root.media.length;

                var m = {
                    "player": root.media.player,
                    "title": root.media.title,
                    "artist": root.media.artist,
                    "art_url": root.media.art_url,
                    "status": root.media.status,
                    "position": newPos,
                    "length": root.media.length
                };
                root.media = m;
            }
        }
    }

    // Process to listen for pactl events and update status in real-time
    Process {
        id: pactlSubscribe

        command: ["pactl", "subscribe"]
        running: true
        onExited: {
            if (!audioAction.running)
                restartSubscription.restart();
        }

        stdout: SplitParser {
            onRead: data => {
                // Trigger status check on events (sink, source, sink-input changes)
                if (pendingOutVol === -1 && pendingInVol === -1 && Object.keys(pendingAppVols).length === 0) {
                    if (!checkStatusProc.running)
                        checkStatusProc.running = true;
                }
            }
        }
    }

    // Timer to poll audio status every 2 seconds as a fallback
    Timer {
        id: refreshTimer

        interval: 2000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            if (pendingOutVol === -1 && pendingInVol === -1 && Object.keys(pendingAppVols).length === 0) {
                if (!checkStatusProc.running)
                    checkStatusProc.running = true;
            }
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: 240
                readonly property int cardHeight: mainLayout.implicitHeight + 20
                property real animSlideX: -240
                property real animSlideY: -320
                property real animProgress: 0
                property real animOpacity: 0
                property int activeSection: root.pageSections[root.launchPage] ?? root.lastActiveSection
                property int activeSubIndex: root.launchPage ? 0 : root.lastActiveSubIndex
                property bool isLoaded: false
                property bool showFocusHighlight: root.isKeyboardTriggered
                property string focusHighlightColor: showFocusHighlight ? "#30d5c4a1" : "transparent"

                Connections {
                    target: root
                    function onFocusPage(section) {
                        win.activeSection = section;
                        win.activeSubIndex = 0;
                    }
                }

                function getMaxItemsForSection(section) {
                    if (section === 0) {
                        if (!root.media)
                            return 0;

                        var count = 3;
                        if (root.media && root.media.length > 0)
                            count += 1;

                        return count;
                    } else if (section === 1) {
                        if (root.defaultSink && !root.defaultSink.muted)
                            return root.outputProfile ? 2 + root.overdriveChoices.length : 2;

                        return 1;
                    } else if (section === 2) {
                        if (root.defaultSource && !root.defaultSource.muted)
                            return 2;

                        return 1;
                    } else if (section === 3) {
                        var count = 1;
                        if (root.devicesDropdownOpen) {
                            count += root.sinks.length;
                            count += root.sources.length;
                        }
                        return count;
                    } else if (section === 4) {
                        return root.apps.length;
                    } else if (section === 5 && !audioAction.running) {
                        return root.headerActions.length;
                    } else if (section === 6 && root.outputProfile) {
                        if (!root.profilesOpen)
                            return 1;
                        return root.isBluetoothOutput ? 1 : (1 + root.profileChoices.length);
                    }
                    return 0;
                }

                function getMediaItemIndex(sub) {
                    var items = ["prev", "play", "next"];
                    if (root.media && root.media.length > 0)
                        items.push("slider");

                    return items[sub] || null;
                }

                function getDeviceItem(sub) {
                    if (sub === 0)
                        return {
                            "type": "header"
                        };

                    var current = 1;
                    for (var i = 0; i < root.sinks.length; i++) {
                        if (current === sub)
                            return {
                                "type": "sink",
                                "index": i,
                                "data": root.sinks[i]
                            };

                        current++;
                    }
                    for (var j = 0; j < root.sources.length; j++) {
                        if (current === sub)
                            return {
                                "type": "source",
                                "index": j,
                                "data": root.sources[j]
                            };

                        current++;
                    }
                    return null;
                }

                function navigateSubIndex(dir) {
                    var maxItems = getMaxItemsForSection(win.activeSection);
                    if (maxItems > 0)
                        win.activeSubIndex = (win.activeSubIndex + dir + maxItems) % maxItems;
                    else
                        win.activeSubIndex = 0;
                }

                function adjustSlider(dir) {
                    if (win.activeSection === 0) {
                        var item = getMediaItemIndex(win.activeSubIndex);
                        if (item === "slider" && root.media && root.media.length > 0) {
                            var step = 5;
                            var targetSecs = Math.max(0, Math.min(root.media.position + dir * step, root.media.length));
                            var m = {
                                "player": root.media.player,
                                "title": root.media.title,
                                "artist": root.media.artist,
                                "art_url": root.media.art_url,
                                "status": root.media.status,
                                "position": targetSecs,
                                "length": root.media.length
                            };
                            root.media = m;
                            Quickshell.execDetached(["playerctl", "--player=" + root.media.player, "position", String(Math.round(targetSecs))]);
                            mediaRefreshTimer.running = true;
                            return true;
                        }
                    } else if (win.activeSection === 1) {
                        if (win.activeSubIndex === 1 && root.defaultSink && !root.defaultSink.muted) {
                            var newVol = Math.max(0, Math.min(root.defaultSink.volume + dir * 5, root.maxOutputSliderPct));
                            root.defaultSink.volume = newVol;
                            root.pendingOutVol = newVol;
                            return true;
                        }
                    } else if (win.activeSection === 2) {
                        if (win.activeSubIndex === 1 && root.defaultSource && !root.defaultSource.muted) {
                            var newVol = Math.max(0, Math.min(root.defaultSource.volume + dir * 5, 100));
                            root.defaultSource.volume = newVol;
                            root.pendingInVol = newVol;
                            return true;
                        }
                    } else if (win.activeSection === 4) {
                        if (root.apps.length > 0 && win.activeSubIndex < root.apps.length) {
                            var app = root.apps[win.activeSubIndex];
                            if (!app.muted) {
                                var newVol = Math.max(0, Math.min(app.volume + dir * 5, 100));
                                app.volume = newVol;
                                var temp = root.pendingAppVols;
                                temp[app.index] = newVol;
                                root.pendingAppVols = temp;
                                return true;
                            }
                        }
                    }
                    return false;
                }

                function triggerActiveElement() {
                    if (win.activeSection === 0) {
                        var item = getMediaItemIndex(win.activeSubIndex);
                        if (item === "prev") {
                            Quickshell.execDetached(["playerctl", "--player=" + root.media.player, "previous"]);
                            mediaRefreshTimer.running = true;
                        } else if (item === "play") {
                            if (root.media) {
                                var m = {
                                    "player": root.media.player,
                                    "title": root.media.title,
                                    "artist": root.media.artist,
                                    "art_url": root.media.art_url,
                                    "status": (root.media.status === "Playing") ? "Paused" : "Playing",
                                    "position": root.media.position,
                                    "length": root.media.length
                                };
                                root.media = m;
                            }
                            Quickshell.execDetached(["playerctl", "--player=" + root.media.player, "play-pause"]);
                            mediaRefreshTimer.running = true;
                        } else if (item === "next") {
                            Quickshell.execDetached(["playerctl", "--player=" + root.media.player, "next"]);
                            mediaRefreshTimer.running = true;
                        }
                    } else if (win.activeSection === 1) {
                        if (win.activeSubIndex === 0)
                            root.toggleMute(false);
                        else if (root.outputProfile && win.activeSubIndex >= 2) {
                            const tier = root.overdriveChoices[win.activeSubIndex - 2];
                            if (tier)
                                root.setOverdrive(tier.id);
                        }
                    } else if (win.activeSection === 2) {
                        if (win.activeSubIndex === 0)
                            root.toggleMute(true);
                    } else if (win.activeSection === 3) {
                        var dev = getDeviceItem(win.activeSubIndex);
                        if (dev) {
                            if (dev.type === "header") {
                                root.devicesDropdownOpen = !root.devicesDropdownOpen;
                            } else if (dev.type === "sink") {
                                root.runAudioAction("Switching output…", ["--set-output", dev.data.target || dev.data.name]);
                            } else if (dev.type === "source") {
                                root.runAudioAction("Switching input…", ["--set-input", dev.data.name]);
                            }
                        }
                    } else if (win.activeSection === 5) {
                        root.triggerHeaderAction(root.headerActions[win.activeSubIndex]);
                    } else if (win.activeSection === 6 && root.outputProfile) {
                        if (!root.profilesOpen || win.activeSubIndex === 0) {
                            root.profilesOpen = !root.profilesOpen;
                            win.activeSubIndex = 0;
                        } else {
                            const choice = root.profileChoices[win.activeSubIndex - 1];
                            if (choice)
                                root.selectSoundProfile(choice.id);
                        }
                    }
                }

                function closePopup() {
                    if (isClosing)
                        return;

                    isClosing = true;
                    exitAnim.start();
                }

                onActiveSectionChanged: {
                    if (isLoaded)
                        root.saveFocusState(activeSection, activeSubIndex);
                }
                onActiveSubIndexChanged: {
                    if (isLoaded)
                        root.saveFocusState(activeSection, activeSubIndex);
                }
                screen: modelData
                color: "transparent"
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: true
                implicitWidth: cardWidth + 1
                implicitHeight: theme.floatingMode ? (cardHeight + 1) : (cardHeight + 2 * endStub)
                Component.onCompleted: {
                    isLoaded = true;
                    win.animSlideX = -win.cardWidth;
                    win.animSlideY = -Math.max(120, win.cardHeight);
                    introAnim.start();
                }

                Connections {
                    function onRequestClose() {
                        win.closePopup();
                    }

                    target: root
                }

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

                ParallelAnimation {
                    id: introAnim

                    NumberAnimation {
                        target: win
                        property: "animSlideX"
                        from: -win.cardWidth
                        to: 0
                        duration: 180
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animSlideY"
                        from: -Math.max(120, win.cardHeight)
                        to: 0
                        duration: 180
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animProgress"
                        from: 0
                        to: 1
                        duration: 220
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animOpacity"
                        from: 0.2
                        to: 1
                        duration: 140
                        easing.type: Easing.OutCubic
                    }
                }

                ParallelAnimation {
                    id: exitAnim

                    onStopped: Qt.quit()

                    NumberAnimation {
                        target: win
                        property: "animSlideX"
                        from: 0
                        to: -win.cardWidth
                        duration: 130
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animSlideY"
                        from: 0
                        to: -Math.max(120, win.cardHeight)
                        duration: 130
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animProgress"
                        from: 1
                        to: 0
                        duration: 150
                        easing.type: Easing.InCubic
                    }

                    NumberAnimation {
                        target: win
                        property: "animOpacity"
                        from: 1
                        to: 0
                        duration: 120
                        easing.type: Easing.InCubic
                    }
                }

                HyprlandFocusGrab {
                    active: !win.isClosing
                    windows: [win]
                    onCleared: {
                        win.closePopup();
                    }
                }

                Bar.BarAttachment {
                    id: barAttachment
                    screenName: win.screen?.name ?? ""
                }

                // Full-bar seam lines extending from popup corners along the bar edge
                Rectangle {
                    visible: barAttachment.expanded
                    readonly property real fullLen: Math.max(0, theme.floatingMode ? (cardViewport.x + 1) : (cardViewport.y + 1))
                    readonly property real curLen: fullLen * win.animProgress

                    x: theme.floatingMode ? (cardViewport.x + 1 - curLen) : 0
                    y: theme.floatingMode ? 0 : (cardViewport.y + 1 - curLen)
                    width: theme.floatingMode ? curLen : 1
                    height: theme.floatingMode ? 1 : curLen
                    color: theme.accent
                    opacity: win.animOpacity
                }

                Rectangle {
                    visible: barAttachment.expanded
                    readonly property real startPos: theme.floatingMode ? (cardViewport.x + cardViewport.width - 1) : (cardViewport.y + cardViewport.height - 1)
                    readonly property real fullLen: Math.max(0, (theme.floatingMode ? parent.width : parent.height) - startPos)
                    readonly property real curLen: fullLen * win.animProgress

                    x: theme.floatingMode ? startPos : 0
                    y: theme.floatingMode ? 0 : startPos
                    width: theme.floatingMode ? curLen : 1
                    height: theme.floatingMode ? 1 : curLen
                    color: theme.accent
                    opacity: win.animOpacity
                }

                Item {
                    id: cardViewport

                    x: theme.floatingMode ? (parent.width - win.cardWidth - win.endStub) : 1
                    y: theme.floatingMode ? 1 : (parent.height - win.cardHeight - win.endStub)
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Rectangle {
                        // Adjusted slider
                        id: audioCard
                        x: theme.floatingMode ? 0 : (win.animSlideX - (barAttachment.expanded ? 1 : 0))
                        y: theme.floatingMode ? (win.animSlideY - (barAttachment.expanded ? 1 : 0)) : 0
                        width: parent.width + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        height: parent.height + (theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        opacity: win.animOpacity
                        color: theme.popupBgColor
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        antialiasing: false
                        focus: true
                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                win.closePopup();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Tab) {
                                win.showFocusHighlight = true;
                                var attempts = 0;
                                var nextSec = win.activeSection;
                                while (attempts < 7) {
                                    if ((event.modifiers & Qt.ShiftModifier) || (event.modifiers & Qt.ControlModifier))
                                        nextSec = (nextSec + 6) % 7;
                                    else
                                        nextSec = (nextSec + 1) % 7;
                                    if (win.getMaxItemsForSection(nextSec) > 0) {
                                        win.activeSection = nextSec;
                                        break;
                                    }
                                    attempts++;
                                }
                                win.activeSubIndex = 0;
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Right) {
                                win.showFocusHighlight = true;
                                if (event.key === Qt.Key_Right && win.adjustSlider(1)) {} else {
                                    win.navigateSubIndex(1);
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Left) {
                                win.showFocusHighlight = true;
                                if (event.key === Qt.Key_Left && win.adjustSlider(-1)) {} else {
                                    win.navigateSubIndex(-1);
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Space) {
                                win.showFocusHighlight = true;
                                const muteSelected = (win.activeSection === 1 || win.activeSection === 2) && win.activeSubIndex === 0;
                                if (!event.isAutoRepeat || (win.activeSection !== 5 && !muteSelected))
                                    win.triggerActiveElement();
                                event.accepted = true;
                            }
                        }
                        Component.onCompleted: {
                            forceActiveFocus();
                        }

                        // Main Column Layout
                        Column {
                            id: mainLayout

                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.margins: 10
                            spacing: 8

                            RowLayout {
                                width: parent.width
                                spacing: 4

                                Panel.Caption {
                                    text: root.defaultSink?.muted ? "󰝟" : "󰕾"
                                    font.pixelSize: 12
                                }

                                Panel.Caption {
                                    Layout.fillWidth: true
                                    text: "Audio"
                                    font.pixelSize: 9
                                    font.bold: true
                                }

                                HeaderAction {
                                    text: "󰓃"
                                    description: "Cycle audio output"
                                    enabled: root.canCycleOutput && !audioAction.running
                                    selected: win.showFocusHighlight && win.activeSection === 5 && root.headerActions[win.activeSubIndex] === "output"
                                    onClicked: root.triggerHeaderAction("output")
                                }

                                HeaderAction {
                                    text: "󰑖"
                                    description: "Switch media player"
                                    enabled: root.mediaSources.length > 1 && !audioAction.running && !root.mediaSwitching
                                    selected: win.showFocusHighlight && win.activeSection === 5 && root.headerActions[win.activeSubIndex] === "media"
                                    onClicked: root.triggerHeaderAction("media")
                                }

                                HeaderAction {
                                    text: root.confirmAudioRestart ? "󰄬" : "󰑐"
                                    description: root.confirmAudioRestart ? "Confirm restart audio" : "Restart audio"
                                    enabled: !audioAction.running
                                    selected: root.confirmAudioRestart || (win.showFocusHighlight && win.activeSection === 5 && root.headerActions[win.activeSubIndex] === "restart")
                                    onClicked: root.triggerHeaderAction("restart")
                                }
                            }

                            Panel.Caption {
                                width: parent.width
                                text: root.confirmAudioRestart ? "Press again to restart audio." : root.audioActionStatus
                                visible: text !== ""
                                wrapMode: Text.Wrap
                            }

                            Rectangle {
                                width: parent.width
                                height: 1
                                color: Panel.Colors.line
                            }

                            // --- SECTION 0: MEDIA PLAYER WIDGET ---
                            Column {
                                id: mediaSection

                                width: parent.width
                                spacing: 6
                                visible: root.media !== null
                                // Animated fade + slide when switching media source
                                opacity: root.mediaFade

                                Row {
                                    width: parent.width
                                    spacing: 8

                                    // Cover Art Image or Fallback Box
                                    Rectangle {
                                        width: 48
                                        height: 48
                                        color: theme.bg_light
                                        radius: 0
                                        border.width: 1
                                        border.color: theme.accent

                                        Image {
                                            id: artImage

                                            anchors.fill: parent
                                            source: (root.media && root.media.art_url) ? root.media.art_url : ""
                                            fillMode: Image.PreserveAspectCrop
                                            visible: source.toString() !== ""
                                            asynchronous: true
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰎆"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 18
                                            visible: !artImage.visible
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    // Media Info and Controls
                                    Column {
                                        width: parent.width - 56 // 48 width + 8 spacing
                                        spacing: 2
                                        anchors.verticalCenter: parent.verticalCenter

                                        // Title row with source indicator on the right
                                        Row {
                                            width: parent.width
                                            spacing: 6

                                            Text {
                                                width: parent.width - sourceIndicator.implicitWidth - 6
                                                text: root.media ? root.media.title : ""
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                font.bold: true
                                                elide: Text.ElideRight
                                                renderType: Text.NativeRendering
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            // Source indicator: small dots, one filled per available source
                                            Row {
                                                id: sourceIndicator

                                                spacing: 3
                                                anchors.verticalCenter: parent.verticalCenter
                                                visible: root.mediaSources.length > 1
                                                height: 8

                                                Repeater {
                                                    model: root.mediaSources

                                                    delegate: Rectangle {
                                                        width: 5
                                                        height: 5
                                                        radius: 0
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        color: index === root.currentMediaSourceIndex() ? theme.accent : theme.bg_light
                                                        border.width: 1
                                                        border.color: theme.accent
                                                        opacity: index === root.currentMediaSourceIndex() ? 1 : 0.55
                                                    }
                                                }
                                            }
                                        }

                                        Text {
                                            width: parent.width
                                            text: root.media ? (root.media.artist ? root.media.artist + " • " + root.media.player : root.media.player) : ""
                                            color: theme.accent
                                            opacity: 0.6
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            elide: Text.ElideRight
                                            renderType: Text.NativeRendering
                                        }

                                        // Media Controls Row
                                        Row {
                                            spacing: 12
                                            anchors.topMargin: 2

                                            Text {
                                                id: prevBtn

                                                text: "prev"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                renderType: Text.NativeRendering

                                                Rectangle {
                                                    anchors.fill: parent
                                                    color: (win.activeSection === 0 && win.getMediaItemIndex(win.activeSubIndex) === "prev") ? win.focusHighlightColor : "transparent"
                                                    radius: 0
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    onEntered: prevBtn.color = theme.accent
                                                    onExited: prevBtn.color = theme.accent
                                                    onClicked: {
                                                        Quickshell.execDetached(["playerctl", "--player=" + root.media.player, "previous"]);
                                                        mediaRefreshTimer.running = true;
                                                    }
                                                }
                                            }

                                            Text {
                                                id: playBtn

                                                text: (root.media && root.media.status === "Playing") ? "pause" : "play"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                renderType: Text.NativeRendering

                                                Rectangle {
                                                    anchors.fill: parent
                                                    color: (win.activeSection === 0 && win.getMediaItemIndex(win.activeSubIndex) === "play") ? win.focusHighlightColor : "transparent"
                                                    radius: 0
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    onEntered: playBtn.color = theme.accent
                                                    onExited: playBtn.color = theme.accent
                                                    onClicked: {
                                                        // Instant toggle visual feedback by creating a new object reference
                                                        if (root.media) {
                                                            var m = {
                                                                "player": root.media.player,
                                                                "title": root.media.title,
                                                                "artist": root.media.artist,
                                                                "art_url": root.media.art_url,
                                                                "status": (root.media.status === "Playing") ? "Paused" : "Playing",
                                                                "position": root.media.position,
                                                                "length": root.media.length
                                                            };
                                                            root.media = m;
                                                        }
                                                        Quickshell.execDetached(["playerctl", "--player=" + root.media.player, "play-pause"]);
                                                        mediaRefreshTimer.running = true;
                                                    }
                                                }
                                            }

                                            Text {
                                                id: nextBtn

                                                text: "next"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                renderType: Text.NativeRendering

                                                Rectangle {
                                                    anchors.fill: parent
                                                    color: (win.activeSection === 0 && win.getMediaItemIndex(win.activeSubIndex) === "next") ? win.focusHighlightColor : "transparent"
                                                    radius: 0
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    onEntered: nextBtn.color = theme.accent
                                                    onExited: nextBtn.color = theme.accent
                                                    onClicked: {
                                                        Quickshell.execDetached(["playerctl", "--player=" + root.media.player, "next"]);
                                                        mediaRefreshTimer.running = true;
                                                    }
                                                }
                                            }
                                        }

                                        // Duration Slider Row
                                        Row {
                                            width: parent.width
                                            spacing: 6
                                            anchors.topMargin: 2
                                            visible: root.media !== null && root.media.length > 0

                                            Text {
                                                id: posText

                                                text: root.formatTime(root.media ? root.media.position : 0)
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                renderType: Text.NativeRendering
                                            }

                                            // Progress bar slider
                                            Rectangle {
                                                id: progressSlider

                                                width: parent.width - posText.implicitWidth - lenText.implicitWidth - 12
                                                height: 4
                                                color: theme.bg_light
                                                anchors.verticalCenter: parent.verticalCenter

                                                Rectangle {
                                                    height: parent.height
                                                    width: (root.media && root.media.length > 0) ? (parent.width * Math.min(1, root.media.position / root.media.length)) : 0
                                                    color: theme.accent
                                                }

                                                Rectangle {
                                                    anchors.fill: parent
                                                    color: (win.activeSection === 0 && win.getMediaItemIndex(win.activeSubIndex) === "slider") ? win.focusHighlightColor : "transparent"
                                                    radius: 0
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    enabled: root.media && root.media.length > 0
                                                    onClicked: mouse => {
                                                        var pct = mouse.x / width;
                                                        var targetSecs = pct * root.media.length;
                                                        // Update local UI immediately
                                                        if (root.media) {
                                                            var m = {
                                                                "player": root.media.player,
                                                                "title": root.media.title,
                                                                "artist": root.media.artist,
                                                                "art_url": root.media.art_url,
                                                                "status": root.media.status,
                                                                "position": targetSecs,
                                                                "length": root.media.length
                                                            };
                                                            root.media = m;
                                                        }
                                                        Quickshell.execDetached(["playerctl", "--player=" + root.media.player, "position", String(Math.round(targetSecs))]);
                                                        mediaRefreshTimer.running = true;
                                                    }
                                                }
                                            }

                                            Text {
                                                id: lenText

                                                text: (root.media && root.media.length > 0) ? root.formatTime(root.media.length) : "--:--"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                renderType: Text.NativeRendering
                                            }
                                        }
                                    }
                                }

                                // Separator below media widget
                                Rectangle {
                                    width: parent.width
                                    height: 1
                                    color: theme.accent
                                    opacity: 0.25
                                }

                                transform: Translate {
                                    id: mediaSectionTranslate

                                    y: root.mediaSlide
                                }
                            }

                            // --- SECTION 1: MASTER OUTPUT ---
                            Column {
                                width: parent.width
                                spacing: 3

                                Item {
                                    width: parent.width
                                    height: 14

                                    Text {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        readonly property string odSuffix: root.activeOverdrive === "25" ? " (+25% OD)" : (root.activeOverdrive === "50" ? " (+50% OD)" : "")
                                        text: (root.defaultSink ? (root.defaultSink.muted ? "󰝟" : (root.defaultSink.is_bluetooth ? "󰂰" : (root.defaultSink.icon === "audio-headphones" ? "󰋋" : "󰕾"))) : "󰝟") + " Output: " + (root.defaultSink ? (root.defaultSink.muted ? "Muted" : root.defaultSink.volume + "%" + odSuffix) : "0%")
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                    }

                                    Text {
                                        id: muteText

                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: root.defaultSink && root.defaultSink.muted ? "Unmute" : "Mute"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering

                                        Rectangle {
                                            anchors.fill: parent
                                            color: (win.activeSection === 1 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                            radius: 0
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: muteText.color = theme.accent
                                            onExited: muteText.color = theme.accent
                                            onClicked: root.toggleMute(false)
                                        }
                                    }
                                }

                                // Master Output Horizontal Slider
                                Item {
                                    width: parent.width
                                    height: visible ? 8 : 0
                                    visible: root.defaultSink && !root.defaultSink.muted

                                    // Block-style Slider
                                    Row {
                                        id: masterSliderBlocks

                                        property int totalBlocks: 15
                                        property double currentVal: root.defaultSink ? root.defaultSink.volume / root.maxOutputSliderPct : 0

                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        height: 5
                                        spacing: 1

                                        Repeater {
                                            model: masterSliderBlocks.totalBlocks

                                            delegate: Rectangle {
                                                height: parent.height
                                                width: (masterSliderBlocks.width - (masterSliderBlocks.spacing * (masterSliderBlocks.totalBlocks - 1))) / masterSliderBlocks.totalBlocks
                                                color: (index < Math.round(masterSliderBlocks.currentVal * masterSliderBlocks.totalBlocks)) ? theme.accent : theme.bg_light
                                            }
                                        }
                                    }

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 1 && win.activeSubIndex === 1) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    MouseArea {
                                        function updateVol(mouseX) {
                                            if (root.defaultSink) {
                                                var clampedX = Math.max(0, Math.min(mouseX, parent.width));
                                                var pct = Math.round((clampedX / parent.width) * root.maxOutputSliderPct);
                                                root.defaultSink.volume = pct; // Instant visual feedback
                                                root.pendingOutVol = pct; // Queue command apply
                                            }
                                        }

                                        anchors.fill: parent
                                        preventStealing: true
                                        onWheel: wheel => {
                                            if (root.defaultSink) {
                                                var change = wheel.angleDelta.y > 0 ? 2 : -2;
                                                var newVol = Math.max(0, Math.min(root.defaultSink.volume + change, root.maxOutputSliderPct));
                                                root.defaultSink.volume = newVol;
                                                root.pendingOutVol = newVol;
                                            }
                                        }
                                        onPressed: mouse => {
                                            updateVol(mouse.x);
                                        }
                                        onPositionChanged: mouse => {
                                            updateVol(mouse.x);
                                        }
                                    }
                                }

                                // Safe Pre-Limiter Overdrive Strip
                                RowLayout {
                                    width: parent.width
                                    spacing: 4
                                    visible: root.defaultSink && !root.defaultSink.muted && root.outputProfile !== null

                                    Text {
                                        Layout.fillWidth: true
                                        text: "󱐋 Overdrive"
                                        color: root.activeOverdrive !== "off" ? theme.accent : Panel.Colors.muted
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        font.bold: root.activeOverdrive !== "off"
                                        renderType: Text.NativeRendering
                                    }

                                    Repeater {
                                        model: root.overdriveChoices
                                        delegate: Rectangle {
                                            id: odChip
                                            required property int index
                                            required property var modelData
                                            readonly property bool selected: root.activeOverdrive === modelData.id
                                            readonly property bool focused: win.activeSection === 1 && win.activeSubIndex === index + 2
                                            implicitWidth: 36
                                            implicitHeight: 16
                                            radius: 0
                                            color: focused ? win.focusHighlightColor : (selected ? Panel.Colors.highlight : (odMouse.containsMouse ? Panel.Colors.line : "transparent"))
                                            border.width: 1
                                            border.color: selected ? theme.accent : Panel.Colors.line

                                            Text {
                                                anchors.centerIn: parent
                                                text: odChip.modelData.label
                                                color: theme.accent
                                                opacity: odChip.selected ? 1 : 0.72
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                font.bold: odChip.selected
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: odMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                enabled: !dspWrite.running
                                                onClicked: root.setOverdrive(odChip.modelData.id)
                                            }
                                        }
                                    }
                                }
                            }

                            // --- SECTION 2: MIC INPUT ---
                            Column {
                                width: parent.width
                                spacing: 3

                                Item {
                                    width: parent.width
                                    height: 14

                                    Text {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: (root.defaultSource && root.defaultSource.muted ? "󰍭" : "󰍬") + " Input: " + (root.defaultSource ? (root.defaultSource.muted ? "Muted" : root.defaultSource.volume + "%") : "0%")
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                    }

                                    Text {
                                        id: micMuteText

                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: root.defaultSource && root.defaultSource.muted ? "Unmute" : "Mute"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering

                                        Rectangle {
                                            anchors.fill: parent
                                            color: (win.activeSection === 2 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                            radius: 0
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: micMuteText.color = theme.accent
                                            onExited: micMuteText.color = theme.accent
                                            onClicked: root.toggleMute(true)
                                        }
                                    }
                                }

                                // Mic Input Horizontal Slider
                                Item {
                                    width: parent.width
                                    height: visible ? 8 : 0
                                    visible: root.defaultSource && !root.defaultSource.muted

                                    // Block-style Slider
                                    Row {
                                        id: micSliderBlocks

                                        property int totalBlocks: 15
                                        property double currentVal: root.defaultSource ? root.defaultSource.volume / 100 : 0

                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        height: 5
                                        spacing: 1

                                        Repeater {
                                            model: micSliderBlocks.totalBlocks

                                            delegate: Rectangle {
                                                height: parent.height
                                                width: (micSliderBlocks.width - (micSliderBlocks.spacing * (micSliderBlocks.totalBlocks - 1))) / micSliderBlocks.totalBlocks
                                                color: (index < Math.round(micSliderBlocks.currentVal * micSliderBlocks.totalBlocks)) ? theme.accent : theme.bg_light
                                            }
                                        }
                                    }

                                    Rectangle {
                                        anchors.fill: parent
                                        color: (win.activeSection === 2 && win.activeSubIndex === 1) ? win.focusHighlightColor : "transparent"
                                        radius: 0
                                    }

                                    MouseArea {
                                        function updateVol(mouseX) {
                                            if (root.defaultSource) {
                                                var clampedX = Math.max(0, Math.min(mouseX, parent.width));
                                                var pct = Math.round((clampedX / parent.width) * 100);
                                                root.defaultSource.volume = pct; // Instant visual feedback
                                                root.pendingInVol = pct; // Queue command apply
                                            }
                                        }

                                        anchors.fill: parent
                                        preventStealing: true
                                        onWheel: wheel => {
                                            if (root.defaultSource) {
                                                var change = wheel.angleDelta.y > 0 ? 2 : -2;
                                                var newVol = Math.max(0, Math.min(root.defaultSource.volume + change, 100));
                                                root.defaultSource.volume = newVol;
                                                root.pendingInVol = newVol;
                                            }
                                        }
                                        onPressed: mouse => {
                                            updateVol(mouse.x);
                                        }
                                        onPositionChanged: mouse => {
                                            updateVol(mouse.x);
                                        }
                                    }
                                }

                                // Mic Denoise (Off / RNNoise / DeepFilterNet)
                                RowLayout {
                                    width: parent.width
                                    spacing: 4
                                    visible: root.defaultSource && !root.defaultSource.muted

                                    Text {
                                        Layout.fillWidth: true
                                        text: "󱑽 Denoise"
                                        color: (root.micDsp.denoise || "off") !== "off" ? theme.accent : Panel.Colors.muted
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        font.bold: (root.micDsp.denoise || "off") !== "off"
                                        renderType: Text.NativeRendering
                                    }

                                    Repeater {
                                        model: root.micDenoiseChoices
                                        delegate: OptionChip {
                                            required property var modelData
                                            label: modelData.label
                                            chipWidth: 32
                                            selected: (root.micDsp.denoise || "off") === modelData.id
                                            onClicked: root.sendMicRequest("denoise", modelData.id)
                                        }
                                    }
                                }

                                // Mic Polish (Broadcast Voice Chain + De-Esser + WebRTC Echo Cancel + Safe Sidetone)
                                RowLayout {
                                    width: parent.width
                                    spacing: 4
                                    visible: root.defaultSource && !root.defaultSource.muted

                                    Text {
                                        Layout.fillWidth: true
                                        text: root.micDsp.auto_active ? "󰍬 Auto" : "󰍬 Mic FX"
                                        color: (root.micDsp.voice || root.micDsp.aec || root.micDsp.sidetone) ? theme.accent : Panel.Colors.muted
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        font.bold: Boolean(root.micDsp.voice || root.micDsp.aec || root.micDsp.sidetone)
                                        renderType: Text.NativeRendering
                                    }

                                    OptionChip {
                                        label: "Voice"
                                        chipWidth: 38
                                        selected: Boolean(root.micDsp.voice)
                                        onClicked: root.sendMicRequest("voice", root.micDsp.voice ? "off" : "on")
                                    }

                                    OptionChip {
                                        label: "AEC"
                                        chipWidth: 32
                                        selected: Boolean(root.micDsp.aec)
                                        onClicked: root.sendMicRequest("aec", root.micDsp.aec ? "off" : "on")
                                    }

                                    OptionChip {
                                        label: "Sidetone"
                                        chipWidth: 48
                                        selected: Boolean(root.micDsp.sidetone)
                                        onClicked: root.sendMicRequest("sidetone", root.micDsp.sidetone ? "off" : "on")
                                    }
                                }
                            }

                            // --- SECTION 5: APP VOLUMES ---
                            Column {
                                width: parent.width
                                spacing: 6
                                visible: root.apps.length > 0

                                Text {
                                    text: "App Volumes"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }

                                Column {
                                    width: parent.width
                                    spacing: 6

                                    Repeater {
                                        model: root.apps

                                        delegate: Column {
                                            width: parent.width
                                            spacing: 2

                                            RowLayout {
                                                width: parent.width
                                                spacing: 5

                                                Text {
                                                    visible: !!modelData.site
                                                    text: modelData.site === "reddit" ? "\uf1a1" : modelData.site === "youtube_music" ? "\uf144" : "\uf16a"
                                                    color: modelData.site === "reddit" ? "#ff764f" : "#ff666e"
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 11
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.name
                                                    textFormat: Text.PlainText
                                                    elide: Text.ElideRight
                                                    color: theme.accent
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 9
                                                    font.bold: true
                                                    renderType: Text.NativeRendering
                                                }

                                                Text {
                                                    text: modelData.volume + "%"
                                                    color: theme.accent
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 8
                                                    renderType: Text.NativeRendering
                                                }
                                            }

                                            Text {
                                                width: parent.width
                                                visible: text.length > 0
                                                text: modelData.title || ""
                                                textFormat: Text.PlainText
                                                elide: Text.ElideRight
                                                color: theme.accent
                                                opacity: 0.68
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                renderType: Text.NativeRendering
                                            }

                                            // App Horizontal Slider
                                            Item {
                                                width: parent.width
                                                height: visible ? 8 : 0
                                                visible: !modelData.muted

                                                // Block-style Slider
                                                Row {
                                                    id: appSliderBlocks

                                                    property int totalBlocks: 15
                                                    property double currentVal: modelData.volume / 100

                                                    anchors.left: parent.left
                                                    anchors.right: parent.right
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    height: 4
                                                    spacing: 1

                                                    Repeater {
                                                        model: appSliderBlocks.totalBlocks

                                                        delegate: Rectangle {
                                                            height: parent.height
                                                            width: (appSliderBlocks.width - (appSliderBlocks.spacing * (appSliderBlocks.totalBlocks - 1))) / appSliderBlocks.totalBlocks
                                                            color: (index < Math.round(appSliderBlocks.currentVal * appSliderBlocks.totalBlocks)) ? theme.accent : theme.bg_light
                                                        }
                                                    }
                                                }

                                                Rectangle {
                                                    anchors.fill: parent
                                                    color: (win.activeSection === 4 && win.activeSubIndex === index) ? win.focusHighlightColor : "transparent"
                                                    radius: 0
                                                }

                                                MouseArea {
                                                    function updateVol(mouseX) {
                                                        var clampedX = Math.max(0, Math.min(mouseX, parent.width));
                                                        var pct = Math.round((clampedX / parent.width) * 100);
                                                        modelData.volume = pct; // Instant feedback
                                                        var temp = root.pendingAppVols;
                                                        temp[modelData.index] = pct;
                                                        root.pendingAppVols = temp;
                                                    }

                                                    anchors.fill: parent
                                                    preventStealing: true
                                                    onWheel: wheel => {
                                                        var change = wheel.angleDelta.y > 0 ? 2 : -2;
                                                        var newVol = Math.max(0, Math.min(modelData.volume + change, 100));
                                                        modelData.volume = newVol;
                                                        var temp = root.pendingAppVols;
                                                        temp[modelData.index] = newVol;
                                                        root.pendingAppVols = temp;
                                                    }
                                                    onPressed: mouse => {
                                                        updateVol(mouse.x);
                                                    }
                                                    onPositionChanged: mouse => {
                                                        updateVol(mouse.x);
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // --- SECTION 6: BLUETOOTH MEDIA ---
                            Column {
                                width: parent.width
                                spacing: 6
                                visible: root.defaultSink && root.defaultSink.is_bluetooth

                                Rectangle {
                                    width: parent.width
                                    height: 1
                                    color: theme.accent
                                    opacity: 0.25
                                }

                                Row {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    spacing: 20

                                    Text {
                                        id: btPrev

                                        text: "󰙣 Prev"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: btPrev.color = theme.accent
                                            onExited: btPrev.color = theme.accent
                                            onClicked: Quickshell.execDetached(["playerctl", "previous"])
                                        }
                                    }

                                    Text {
                                        id: btPlay

                                        text: "󰐊 Play"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: btPlay.color = theme.accent
                                            onExited: btPlay.color = theme.accent
                                            onClicked: Quickshell.execDetached(["playerctl", "play-pause"])
                                        }
                                    }

                                    Text {
                                        id: btNext

                                        text: "󰙡 Next"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: btNext.color = theme.accent
                                            onExited: btNext.color = theme.accent
                                            onClicked: Quickshell.execDetached(["playerctl", "next"])
                                        }
                                    }
                                }
                            }

                            // Separator 1
                            Rectangle {
                                width: parent.width
                                height: 1
                                color: theme.accent
                                opacity: 0.25
                            }

                            // --- SECTION 3: DEVICES ---
                            Rectangle {
                                width: parent.width
                                height: 16
                                color: (win.activeSection === 3 && win.activeSubIndex === 0) ? win.focusHighlightColor : "transparent"
                                radius: 0

                                Text {
                                    id: devicesHeader

                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "Devices " + (root.devicesDropdownOpen ? "󰅀" : "󰅂")
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        root.devicesDropdownOpen = !root.devicesDropdownOpen;
                                    }
                                }
                            }

                            // Dropdown Content
                            Column {
                                width: parent.width
                                spacing: 6
                                visible: root.devicesDropdownOpen

                                // Subheading: Outputs
                                Text {
                                    text: "  Outputs"
                                    color: theme.accent
                                    opacity: 0.6
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }

                                Column {
                                    width: parent.width
                                    spacing: 3

                                    Repeater {
                                        model: root.sinks

                                        delegate: Rectangle {
                                            required property int index
                                            required property var modelData
                                            readonly property bool isActiveSink: modelData.active === true || (modelData.active === undefined && root.defaultSink && root.defaultSink.name === modelData.name)
                                            readonly property bool isFocusedRow: {
                                                var dev = win.getDeviceItem(win.activeSubIndex);
                                                return win.activeSection === 3 && dev && dev.type === "sink" && dev.index === index;
                                            }
                                            readonly property string deviceGlyph: modelData.icon === "audio-headphones-bluetooth" ? "󰂰" : (modelData.icon === "audio-headphones" ? "󰋋" : "󰓃")
                                            width: parent.width
                                            height: 18
                                            color: isFocusedRow ? win.focusHighlightColor : (isActiveSink ? Panel.Colors.highlight : (devMouse.containsMouse ? Panel.Colors.line : "transparent"))
                                            border.width: isActiveSink ? 1 : 0
                                            border.color: theme.accent
                                            radius: 0

                                            Text {
                                                id: devText

                                                anchors.left: parent.left
                                                anchors.leftMargin: 4
                                                anchors.right: devCheck.left
                                                anchors.rightMargin: 4
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: deviceGlyph + "  " + modelData.description.substring(0, 26)
                                                color: theme.accent
                                                opacity: isActiveSink || devMouse.containsMouse ? 1 : 0.72
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                font.bold: isActiveSink
                                                elide: Text.ElideRight
                                                renderType: Text.NativeRendering
                                            }

                                            Text {
                                                id: devCheck
                                                anchors.right: parent.right
                                                anchors.rightMargin: 4
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: isActiveSink ? "✓" : ""
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                font.bold: true
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: devMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: {
                                                    root.runAudioAction("Switching output…", ["--set-output", modelData.target || modelData.name]);
                                                }
                                            }
                                        }
                                    }
                                }

                                // Subheading: Inputs
                                Text {
                                    text: "  Inputs"
                                    color: theme.accent
                                    opacity: 0.6
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                    renderType: Text.NativeRendering
                                }

                                Column {
                                    width: parent.width
                                    spacing: 3

                                    Repeater {
                                        model: root.sources

                                        delegate: Rectangle {
                                            required property int index
                                            required property var modelData
                                            readonly property bool isActiveSource: modelData.active === true || (modelData.active === undefined && root.defaultSource && root.defaultSource.name === modelData.name)
                                            readonly property bool isFocusedRow: {
                                                var dev = win.getDeviceItem(win.activeSubIndex);
                                                return win.activeSection === 3 && dev && dev.type === "source" && dev.index === index;
                                            }
                                            readonly property string deviceGlyph: modelData.icon === "audio-input-microphone-bluetooth" ? "󰂰" : "󰍬"
                                            width: parent.width
                                            height: 18
                                            color: isFocusedRow ? win.focusHighlightColor : (isActiveSource ? Panel.Colors.highlight : (srcMouse.containsMouse ? Panel.Colors.line : "transparent"))
                                            border.width: isActiveSource ? 1 : 0
                                            border.color: theme.accent
                                            radius: 0

                                            Text {
                                                id: srcText

                                                anchors.left: parent.left
                                                anchors.leftMargin: 4
                                                anchors.right: srcCheck.left
                                                anchors.rightMargin: 4
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: deviceGlyph + "  " + modelData.description.substring(0, 26)
                                                color: theme.accent
                                                opacity: isActiveSource || srcMouse.containsMouse ? 1 : 0.72
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                font.bold: isActiveSource
                                                elide: Text.ElideRight
                                                renderType: Text.NativeRendering
                                            }

                                            Text {
                                                id: srcCheck
                                                anchors.right: parent.right
                                                anchors.rightMargin: 4
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: isActiveSource ? "✓" : ""
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                font.bold: true
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                id: srcMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onClicked: {
                                                    root.runAudioAction("Switching input…", ["--set-input", modelData.name]);
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // --- SECTION 6: SOUND PROFILE ---
                            Column {
                                width: parent.width
                                spacing: 5
                                visible: root.outputProfile !== null && root.profileChoices.length > 0

                                Rectangle {
                                    width: parent.width
                                    height: 1
                                    color: Panel.Colors.line
                                }

                                Rectangle {
                                    width: parent.width
                                    height: 20
                                    color: win.activeSection === 6 && win.activeSubIndex === 0 ? win.focusHighlightColor : "transparent"

                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: {
                                            root.profilesOpen = !root.profilesOpen;
                                            if (win.activeSection === 6)
                                                win.activeSubIndex = 0;
                                        }
                                    }

                                    RowLayout {
                                        anchors.fill: parent
                                        spacing: 4

                                        Text {
                                            Layout.fillWidth: true
                                            text: "Sound Profile " + (root.profilesOpen ? "󰅀" : "󰅂")
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 9
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                        }

                                        OptionChip {
                                            Layout.alignment: Qt.AlignVCenter
                                            visible: !root.isBluetoothOutput
                                            label: root.outputProfile?.auto_reason ? ("Auto·" + root.outputProfile.auto_reason) : "Auto"
                                            chipWidth: 32
                                            implicitHeight: 14
                                            selected: root.outputProfile?.auto_profile !== false
                                            onClicked: root.sendEnhancerRequest("auto", root.outputProfile?.auto_profile === false ? "on" : "off")
                                        }

                                        Rectangle {
                                            Layout.alignment: Qt.AlignVCenter
                                            implicitWidth: routeBadgeText.implicitWidth + 8
                                            implicitHeight: 14
                                            color: root.outputProfile && root.outputProfile.route !== "speaker" ? Panel.Colors.highlight : "transparent"
                                            border.width: 1
                                            border.color: Panel.Colors.line
                                            radius: 0

                                            Text {
                                                id: routeBadgeText
                                                anchors.centerIn: parent
                                                text: root.activeRouteLabel
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                renderType: Text.NativeRendering
                                            }
                                        }
                                    }
                                }

                                // Hero card for primary mode (Dynamic)
                                Rectangle {
                                    id: dynamicCard
                                    readonly property var choice: root.profileChoices[0] || ({
                                            id: "dynamic",
                                            label: "Dynamic"
                                        })
                                    readonly property var meta: root.profileMeta[choice.id] || ({
                                            icon: "󰚩",
                                            hint: "Adaptive tuning"
                                        })
                                    readonly property bool selected: root.outputProfile && root.outputProfile.profile === choice.id
                                    readonly property bool focused: win.activeSection === 6 && win.activeSubIndex === 1
                                    visible: root.profilesOpen && !root.isBluetoothOutput && root.profileChoices.length > 0
                                    width: parent.width
                                    height: 28
                                    radius: 0
                                    color: focused ? win.focusHighlightColor : (selected ? Panel.Colors.highlight : (dynamicMouse.containsMouse ? Panel.Colors.line : "transparent"))
                                    border.width: 1
                                    border.color: selected ? theme.accent : Panel.Colors.line

                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.top: parent.top
                                        anchors.bottom: parent.bottom
                                        width: dynamicCard.selected ? 2 : 0
                                        color: theme.accent
                                    }

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: 7
                                        anchors.rightMargin: 7
                                        spacing: 7

                                        Text {
                                            text: dynamicCard.meta.icon
                                            color: theme.accent
                                            opacity: dynamicCard.selected ? 1 : 0.72
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 12
                                            renderType: Text.NativeRendering
                                        }

                                        Column {
                                            Layout.fillWidth: true
                                            spacing: 1

                                            Text {
                                                text: dynamicCard.choice.label
                                                color: theme.accent
                                                opacity: dynamicCard.selected ? 1 : 0.88
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                font.bold: dynamicCard.selected
                                                renderType: Text.NativeRendering
                                            }

                                            Text {
                                                text: dynamicCard.meta.hint
                                                color: Panel.Colors.muted
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                renderType: Text.NativeRendering
                                            }
                                        }

                                        Text {
                                            text: dynamicCard.selected ? "✓" : ""
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 9
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    MouseArea {
                                        id: dynamicMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        enabled: !dspWrite.running
                                        onClicked: root.selectSoundProfile(dynamicCard.choice.id)
                                    }
                                }

                                // 2x2 Grid for Movies / Music / Gaming / Voice
                                Grid {
                                    width: parent.width
                                    columns: 2
                                    spacing: 4
                                    visible: root.profilesOpen && !root.isBluetoothOutput && root.profileChoices.length > 1

                                    Repeater {
                                        model: root.profileChoices.slice(1)
                                        delegate: Rectangle {
                                            id: profileTile
                                            required property int index
                                            required property var modelData
                                            readonly property var meta: root.profileMeta[modelData.id] || ({
                                                    icon: "󰓃",
                                                    hint: ""
                                                })
                                            readonly property bool selected: root.outputProfile && root.outputProfile.profile === modelData.id
                                            readonly property bool focused: win.activeSection === 6 && win.activeSubIndex === index + 2
                                            width: (parent.width - parent.spacing) / 2
                                            height: 29
                                            radius: 0
                                            color: focused ? win.focusHighlightColor : (selected ? Panel.Colors.highlight : (tileMouse.containsMouse ? Panel.Colors.line : "transparent"))
                                            border.width: 1
                                            border.color: selected ? theme.accent : Panel.Colors.line

                                            Rectangle {
                                                anchors.left: parent.left
                                                anchors.top: parent.top
                                                anchors.bottom: parent.bottom
                                                width: profileTile.selected ? 2 : 0
                                                color: theme.accent
                                            }

                                            Column {
                                                anchors.verticalCenter: parent.verticalCenter
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.leftMargin: 7
                                                anchors.rightMargin: 6
                                                spacing: 1

                                                RowLayout {
                                                    width: parent.width
                                                    spacing: 5

                                                    Text {
                                                        text: profileTile.meta.icon
                                                        color: theme.accent
                                                        opacity: profileTile.selected ? 1 : 0.7
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 10
                                                        renderType: Text.NativeRendering
                                                    }

                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: profileTile.modelData.label
                                                        color: theme.accent
                                                        opacity: profileTile.selected ? 1 : 0.84
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 9
                                                        font.bold: profileTile.selected
                                                        elide: Text.ElideRight
                                                        renderType: Text.NativeRendering
                                                    }
                                                }

                                                Text {
                                                    width: parent.width
                                                    text: profileTile.meta.hint
                                                    color: Panel.Colors.muted
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 7
                                                    elide: Text.ElideRight
                                                    renderType: Text.NativeRendering
                                                }
                                            }

                                            MouseArea {
                                                id: tileMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                enabled: !dspWrite.running
                                                onClicked: root.selectSoundProfile(modelData.id)
                                            }
                                        }
                                    }
                                }

                                Text {
                                    visible: root.profilesOpen && root.activeProfileSummary !== ""
                                    width: parent.width
                                    text: root.activeProfileSummary
                                    color: Panel.Colors.muted
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    elide: Text.ElideRight
                                    renderType: Text.NativeRendering
                                }

                                // Output DSP Enhancers (Crossfeed / AutoEQ / Loudness / Surround Stage)
                                Rectangle {
                                    visible: root.profilesOpen
                                    width: parent.width
                                    height: 16
                                    color: "transparent"

                                    RowLayout {
                                        anchors.fill: parent
                                        spacing: 4

                                        Text {
                                            Layout.fillWidth: true
                                            text: "Audio FX " + (root.enhancersOpen ? "󰅀" : "󰅂")
                                            color: theme.accent
                                            opacity: 0.85
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: root.enhancersOpen = !root.enhancersOpen
                                    }
                                }

                                Column {
                                    visible: root.profilesOpen && root.enhancersOpen && root.outputProfile !== null
                                    width: parent.width
                                    spacing: 4

                                    // Loudness EQ (Off / ISO-226 Contour / EBU R128 Night)
                                    RowLayout {
                                        width: parent.width
                                        spacing: 4

                                        Text {
                                            Layout.fillWidth: true
                                            text: "󰖀 Loud"
                                            color: (root.outputProfile?.loudness || "off") !== "off" ? theme.accent : Panel.Colors.muted
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: (root.outputProfile?.loudness || "off") !== "off"
                                            renderType: Text.NativeRendering
                                        }

                                        Repeater {
                                            model: root.loudnessChoices
                                            delegate: OptionChip {
                                                required property var modelData
                                                label: modelData.label
                                                chipWidth: 34
                                                selected: (root.outputProfile?.loudness || "off") === modelData.id
                                                onClicked: root.sendEnhancerRequest("loudness", modelData.id)
                                            }
                                        }
                                    }

                                    // BS2B Crossfeed (Headphones / USB / Bluetooth only)
                                    RowLayout {
                                        width: parent.width
                                        spacing: 4
                                        visible: !root.isSpeakerOutput

                                        Text {
                                            Layout.fillWidth: true
                                            text: "󰋎 Crossfeed"
                                            color: root.outputProfile?.crossfeed ? theme.accent : Panel.Colors.muted
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: Boolean(root.outputProfile?.crossfeed)
                                            renderType: Text.NativeRendering
                                        }

                                        OptionChip {
                                            label: "Off"
                                            chipWidth: 34
                                            selected: !root.outputProfile?.crossfeed
                                            onClicked: root.sendEnhancerRequest("crossfeed", "off")
                                        }

                                        OptionChip {
                                            label: "BS2B"
                                            chipWidth: 40
                                            selected: Boolean(root.outputProfile?.crossfeed)
                                            onClicked: root.sendEnhancerRequest("crossfeed", "on")
                                        }
                                    }

                                    // Surround Upmix & Stage Preset
                                    RowLayout {
                                        width: parent.width
                                        spacing: 4

                                        Text {
                                            Layout.fillWidth: true
                                            text: "󰕾 Surround"
                                            color: root.outputProfile?.surround ? theme.accent : Panel.Colors.muted
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: Boolean(root.outputProfile?.surround)
                                            renderType: Text.NativeRendering
                                        }

                                        Repeater {
                                            model: root.surroundModeChoices
                                            delegate: OptionChip {
                                                required property var modelData
                                                label: modelData.label
                                                chipWidth: 32
                                                selected: (root.outputProfile?.surround_mode || "auto") === modelData.id
                                                onClicked: root.sendEnhancerRequest("surround", modelData.id)
                                            }
                                        }
                                    }

                                    RowLayout {
                                        width: parent.width
                                        spacing: 4
                                        visible: !root.isSpeakerOutput && Boolean(root.outputProfile?.surround)

                                        Text {
                                            Layout.fillWidth: true
                                            text: "󰐿 Stage"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            renderType: Text.NativeRendering
                                        }

                                        Repeater {
                                            model: root.enhancerChoices.stage || []
                                            delegate: OptionChip {
                                                required property var modelData
                                                label: modelData.label
                                                chipWidth: 40
                                                selected: (root.outputProfile?.surround_stage || "studio") === modelData.id
                                                onClicked: root.sendEnhancerRequest("stage", modelData.id)
                                            }
                                        }
                                    }

                                    // Headphone AutoEQ Target Curve (Headphones / USB / Bluetooth only)
                                    Column {
                                        width: parent.width
                                        spacing: 3
                                        visible: !root.isSpeakerOutput

                                        Text {
                                            text: "󰓃 AutoEQ Target"
                                            color: (root.outputProfile?.autoeq || "off") !== "off" ? theme.accent : Panel.Colors.muted
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: (root.outputProfile?.autoeq || "off") !== "off"
                                            renderType: Text.NativeRendering
                                        }

                                        Flow {
                                            width: parent.width
                                            spacing: 4

                                            Repeater {
                                                model: root.enhancerChoices.autoeq || []
                                                delegate: OptionChip {
                                                    required property var modelData
                                                    label: modelData.label
                                                    chipWidth: 36
                                                    selected: (root.outputProfile?.autoeq || "off") === modelData.id
                                                    onClicked: root.sendEnhancerRequest("autoeq", modelData.id)
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // --- SECTION 7: DIAGNOSTICS ---
                            Text {
                                id: diagText

                                width: parent.width
                                text: "PipeWire: " + root.diagnostics.pipewire_version + " | Rate: " + root.diagnostics.sample_rate + "\nOutput: " + root.diagnostics.output_desc
                                color: theme.accent
                                opacity: 0.5
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 7
                                lineHeight: 1.2
                                renderType: Text.NativeRendering
                            }
                        }
                    }
                }
            }
        }
    }
}
