import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "connectivity" as Panel

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    readonly property string audioHelper: homeDir + "/.config/quickshell/volume_popup/get_audio_status"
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
    property var outputProfiles: ({})
    property var profileChoices: []
    property var equalizerChoices: []
    property var equalizerFrequencies: []
    property bool profilesOpen: false
    readonly property var outputProfile: defaultSink ? outputProfiles[defaultSink.name] || null : null
    readonly property var activeEqualizers: outputProfile?.equalizer ? equalizerChoices : []
    readonly property bool canEditSoundProfile: !!outputProfile?.custom && equalizerFrequencies.length > 0
    readonly property string soundProfileContext: canEditSoundProfile ? JSON.stringify([defaultSink.name, outputProfile.route, outputProfile.profile]) : ""
    readonly property string activeProfileLabel: {
        if (!outputProfile)
            return "";
        const choice = profileChoices.find(item => item.id === outputProfile.profile);
        return choice ? choice.label : (outputProfile.profile === "legacy" ? "Legacy" : "");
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

    function toggleAnalogTuning() {
        if (outputProfile && outputProfile.shared)
            sendDspRequest("route", outputProfile.route === "aux" ? "speaker" : "aux");
    }

    function selectIntelligentEqualizer(preset) {
        if (!outputProfile?.equalizer || outputProfile.equalizer === preset)
            return;
        sendDspRequest("ieq", JSON.stringify({
            route: outputProfile.route,
            profile: outputProfile.profile,
            preset: preset
        }));
    }

    function sendDspRequest(kind, value) {
        if (!defaultSink || dspWrite.running)
            return false;
        root.audioActionStatus = "";
        dspWrite.command = ["pw-metadata", "-n", "doty-audio", "0", "request-" + kind + "." + defaultSink.name, value, "Spa:String"];
        dspWrite.running = true;
        return true;
    }

    function saveCustomSoundProfile(context, settings, reset) {
        if (!canEditSoundProfile || context !== soundProfileContext)
            return false;
        return sendDspRequest("custom", JSON.stringify({
            route: outputProfile.route,
            profile: outputProfile.profile,
            settings: settings,
            reset: reset
        }));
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
        var state = {
            "activeSection": sec,
            "activeSubIndex": sub
        };
        var stateStr = JSON.stringify(state);
        saveFocusProc.command = ["sh", "-c", "mkdir -p " + root.homeDir + "/.cache && echo '" + stateStr + "' > " + root.homeDir + "/.cache/quickshell_volume_focus.json"];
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
        onLoaded: {
            try {
                var raw = focusStateFile.text().trim();
                if (raw === "")
                    return;

                var parsed = JSON.parse(raw);
                if (parsed.activeSection !== undefined)
                    root.lastActiveSection = parsed.activeSection;

                if (parsed.activeSubIndex !== undefined)
                    root.lastActiveSubIndex = parsed.activeSubIndex;
            } catch (e) {
                console.log("Failed to parse volume focus state: " + e);
            }
        }
    }

    Theme {
        id: theme
    }

    IpcHandler {
        function close() {
            root.requestClose();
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
                Quickshell.execDetached(["pactl", "set-sink-volume", String(root.defaultSink.index), pendingOutVol + "%"]);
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
        command: ["pw-metadata", "-n", "doty-audio"]

        stdout: StdioCollector {
            onStreamFinished: {
                const currentMetadataId = this.text.match(/^Found "doty-audio" metadata (\d+)$/m)?.[1] || "";
                // The monitor stays bound to the old object after a WirePlumber restart.
                if (dspSubscribe.boundMetadataId !== "" && currentMetadataId !== dspSubscribe.boundMetadataId)
                    dspSubscribe.running = false;
                const profiles = {};
                let choices = [];
                let equalizers = [];
                let frequencies = [];
                for (const line of this.text.split("\n")) {
                    const entry = line.match(/key:'(choices|equalizer-choices|equalizer-frequencies|active\.[^']+)' value:'(.*)' type:'Spa:String:JSON'/);
                    if (!entry)
                        continue;
                    try {
                        const value = JSON.parse(entry[2]);
                        if (entry[1] === "choices")
                            choices = value;
                        else if (entry[1] === "equalizer-choices")
                            equalizers = value;
                        else if (entry[1] === "equalizer-frequencies")
                            frequencies = value;
                        else
                            profiles[entry[1].slice(7)] = value;
                    } catch (error) {
                        console.warn("Could not read audio profile: " + error);
                    }
                }
                root.profileChoices = choices;
                root.equalizerChoices = equalizers;
                root.equalizerFrequencies = frequencies;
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
        command: ["pw-metadata", "-m", "-n", "doty-audio"]
        running: true
        onExited: {
            boundMetadataId = "";
            profileRefresh.restart();
            restartDspSubscription.restart();
        }

        stdout: SplitParser {
            onRead: line => {
                const bound = line.match(/^Found "doty-audio" metadata (\d+)$/);
                if (bound)
                    dspSubscribe.boundMetadataId = bound[1];
                if (/key:'(choices|equalizer-choices|equalizer-frequencies|active\.[^']+)'/.test(line))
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
                property int activeSection: root.lastActiveSection
                property int activeSubIndex: root.lastActiveSubIndex
                property string editingProfileContext: ""
                readonly property bool editingProfile: editingProfileContext !== "" && editingProfileContext === root.soundProfileContext
                readonly property int analogTuningIndex: root.profileChoices.length + 1
                readonly property int profileOptionsIndex: analogTuningIndex + (root.outputProfile?.shared ? 1 : 0)
                property bool isLoaded: false
                property bool showFocusHighlight: root.isKeyboardTriggered
                property string focusHighlightColor: showFocusHighlight ? "#30d5c4a1" : "transparent"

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
                            return 2;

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
                        return root.profilesOpen ? win.profileOptionsIndex + root.activeEqualizers.length + (root.canEditSoundProfile ? 1 : 0) : 1;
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
                            var newVol = Math.max(0, Math.min(root.defaultSink.volume + dir * 5, 100));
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
                    } else if (win.activeSection === 2) {
                        if (win.activeSubIndex === 0)
                            root.toggleMute(true);
                    } else if (win.activeSection === 3) {
                        var dev = getDeviceItem(win.activeSubIndex);
                        if (dev) {
                            if (dev.type === "header") {
                                root.devicesDropdownOpen = !root.devicesDropdownOpen;
                            } else if (dev.type === "sink") {
                                root.runAudioAction("Switching output…", ["--set-output", dev.data.name]);
                            } else if (dev.type === "source") {
                                Quickshell.execDetached(["pactl", "set-default-source", dev.data.name]);
                                checkStatusProc.running = true;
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
                            const equalizer = root.activeEqualizers[win.activeSubIndex - win.profileOptionsIndex];
                            if (choice)
                                root.selectSoundProfile(choice.id);
                            else if (equalizer)
                                root.selectIntelligentEqualizer(equalizer.id);
                            else if (root.canEditSoundProfile && win.activeSubIndex === win.profileOptionsIndex)
                                win.editSoundProfile();
                            else if (root.outputProfile.shared && win.activeSubIndex === win.analogTuningIndex)
                                root.toggleAnalogTuning();
                        }
                    }
                }

                function editSoundProfile() {
                    if (!root.canEditSoundProfile || dspWrite.running)
                        return;
                    win.editingProfileContext = root.soundProfileContext;
                    customSoundProfile.begin(root.outputProfile.custom, win.showFocusHighlight);
                }

                function closeSoundProfileEditor() {
                    win.editingProfileContext = "";
                    audioCard.forceActiveFocus();
                }

                onEditingProfileChanged: {
                    if (!editingProfile && editingProfileContext !== "")
                        closeSoundProfileEditor();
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

                // Full-bar seam lines extending from popup corners along the bar edge
                Rectangle {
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
                        x: theme.floatingMode ? 0 : (win.animSlideX - 1)
                        y: theme.floatingMode ? (win.animSlideY - 1) : 0
                        width: parent.width + (theme.floatingMode ? 0 : 1)
                        height: parent.height + (theme.floatingMode ? 1 : 0)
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
                                        text: (root.defaultSink ? (root.defaultSink.muted ? "󰝟" : (root.defaultSink.is_bluetooth ? "󰋋" : "󰕾")) : "󰝟") + " Output: " + (root.defaultSink ? (root.defaultSink.muted ? "Muted" : root.defaultSink.volume + "%") : "0%")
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
                                        property double currentVal: root.defaultSink ? root.defaultSink.volume / 100 : 0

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
                                                var pct = Math.round((clampedX / parent.width) * 100);
                                                root.defaultSink.volume = pct; // Instant visual feedback
                                                root.pendingOutVol = pct; // Queue command apply
                                            }
                                        }

                                        anchors.fill: parent
                                        preventStealing: true
                                        onWheel: wheel => {
                                            if (root.defaultSink) {
                                                var change = wheel.angleDelta.y > 0 ? 2 : -2;
                                                var newVol = Math.max(0, Math.min(root.defaultSink.volume + change, 100));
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

                                            Text {
                                                text: modelData.name.substring(0, 20) + " (" + modelData.volume + "%)"
                                                color: theme.accent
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
                                            width: parent.width
                                            height: 16
                                            color: {
                                                var dev = win.getDeviceItem(win.activeSubIndex);
                                                if (win.activeSection === 3 && dev && dev.type === "sink" && dev.index === index)
                                                    return win.focusHighlightColor;

                                                return "transparent";
                                            }
                                            radius: 0

                                            Text {
                                                id: devText

                                                anchors.left: parent.left
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: (root.defaultSink && root.defaultSink.name === modelData.name ? "  * " : "    ") + modelData.description.substring(0, 30)
                                                color: root.defaultSink && root.defaultSink.name === modelData.name ? theme.accent : theme.accent
                                                opacity: root.defaultSink && root.defaultSink.name === modelData.name ? 1 : 0.7
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onEntered: {
                                                    if (root.defaultSink && root.defaultSink.name !== modelData.name) {
                                                        devText.color = theme.accent;
                                                        devText.opacity = 1;
                                                    }
                                                }
                                                onExited: {
                                                    if (root.defaultSink && root.defaultSink.name !== modelData.name) {
                                                        devText.color = theme.accent;
                                                        devText.opacity = 0.7;
                                                    }
                                                }
                                                onClicked: {
                                                    root.runAudioAction("Switching output…", ["--set-output", modelData.name]);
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
                                            width: parent.width
                                            height: 16
                                            color: {
                                                var dev = win.getDeviceItem(win.activeSubIndex);
                                                if (win.activeSection === 3 && dev && dev.type === "source" && dev.index === index)
                                                    return win.focusHighlightColor;

                                                return "transparent";
                                            }
                                            radius: 0

                                            Text {
                                                id: srcText

                                                anchors.left: parent.left
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: (root.defaultSource && root.defaultSource.name === modelData.name ? "  * " : "    ") + modelData.description.substring(0, 30)
                                                color: root.defaultSource && root.defaultSource.name === modelData.name ? theme.accent : theme.accent
                                                opacity: root.defaultSource && root.defaultSource.name === modelData.name ? 1 : 0.7
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                renderType: Text.NativeRendering
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                onEntered: {
                                                    if (root.defaultSource && root.defaultSource.name !== modelData.name) {
                                                        srcText.color = theme.accent;
                                                        srcText.opacity = 1;
                                                    }
                                                }
                                                onExited: {
                                                    if (root.defaultSource && root.defaultSource.name !== modelData.name) {
                                                        srcText.color = theme.accent;
                                                        srcText.opacity = 0.7;
                                                    }
                                                }
                                                onClicked: {
                                                    Quickshell.execDetached(["pactl", "set-default-source", modelData.name]);
                                                    checkStatusProc.running = true;
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            Column {
                                width: parent.width
                                spacing: 3
                                visible: root.outputProfile !== null && root.profileChoices.length > 0

                                Rectangle {
                                    width: parent.width
                                    height: 17
                                    color: win.activeSection === 6 && win.activeSubIndex === 0 ? win.focusHighlightColor : "transparent"

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: (root.outputProfile && root.outputProfile.route === "aux" ? "AUX profile" : "Sound profile") + " · " + root.activeProfileLabel + (root.outputProfile && root.outputProfile.surround ? " · Surround" : "") + (root.profilesOpen ? " 󰅀" : " 󰅂")
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        renderType: Text.NativeRendering
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: {
                                            if (win.editingProfile)
                                                win.closeSoundProfileEditor();
                                            root.profilesOpen = !root.profilesOpen;
                                            if (win.activeSection === 6)
                                                win.activeSubIndex = 0;
                                        }
                                    }
                                }

                                Grid {
                                    width: parent.width
                                    columns: 2
                                    spacing: 3
                                    visible: root.profilesOpen && !win.editingProfile

                                    Repeater {
                                        model: root.profileChoices
                                        delegate: Rectangle {
                                            required property int index
                                            required property var modelData
                                            readonly property bool selected: root.outputProfile && root.outputProfile.profile === modelData.id
                                            width: (parent.width - parent.spacing) / 2
                                            height: 17
                                            color: (win.activeSection === 6 && win.activeSubIndex === index + 1) || profileMouse.containsMouse ? win.focusHighlightColor : "transparent"
                                            border.width: selected ? 1 : 0
                                            border.color: theme.accent

                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData.label
                                                color: theme.accent
                                                opacity: selected ? 1 : 0.7
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                                renderType: Text.NativeRendering
                                            }
                                            MouseArea {
                                                id: profileMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                enabled: !dspWrite.running
                                                onClicked: root.selectSoundProfile(modelData.id)
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    width: parent.width
                                    height: 17
                                    visible: root.profilesOpen && !win.editingProfile && root.outputProfile && root.outputProfile.shared
                                    color: win.activeSection === 6 && win.activeSubIndex === win.analogTuningIndex ? win.focusHighlightColor : "transparent"

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: root.outputProfile && root.outputProfile.route === "aux" ? "Use speaker tuning" : "Use AUX tuning"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        enabled: !dspWrite.running
                                        onClicked: root.toggleAnalogTuning()
                                    }
                                }

                                Column {
                                    width: parent.width
                                    spacing: 3
                                    visible: root.profilesOpen && root.activeEqualizers.length > 0

                                    Text {
                                        text: "Intelligent EQ"
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering
                                    }

                                    Grid {
                                        width: parent.width
                                        columns: 2
                                        spacing: 3

                                        Repeater {
                                            model: root.activeEqualizers
                                            delegate: Rectangle {
                                                required property int index
                                                required property var modelData
                                                readonly property bool selected: root.outputProfile?.equalizer === modelData.id
                                                width: (parent.width - parent.spacing) / 2
                                                height: 17
                                                color: (win.activeSection === 6 && win.activeSubIndex === win.profileOptionsIndex + index) || equalizerMouse.containsMouse ? win.focusHighlightColor : "transparent"
                                                border.width: selected ? 1 : 0
                                                border.color: theme.accent

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: modelData.label
                                                    color: theme.accent
                                                    opacity: selected ? 1 : 0.7
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 9
                                                    renderType: Text.NativeRendering
                                                }
                                                MouseArea {
                                                    id: equalizerMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    enabled: !dspWrite.running
                                                    onClicked: root.selectIntelligentEqualizer(modelData.id)
                                                }
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    width: parent.width
                                    height: 17
                                    visible: root.profilesOpen && !win.editingProfile && root.canEditSoundProfile
                                    color: win.activeSection === 6 && win.activeSubIndex === win.profileOptionsIndex ? win.focusHighlightColor : "transparent"

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "Edit " + root.activeProfileLabel
                                        color: theme.accent
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 9
                                        renderType: Text.NativeRendering
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        enabled: !dspWrite.running
                                        onClicked: win.editSoundProfile()
                                    }
                                }

                                CustomSoundProfile {
                                    id: customSoundProfile
                                    width: parent.width
                                    height: implicitHeight
                                    visible: root.profilesOpen && win.editingProfile
                                    profileTheme: theme
                                    frequencies: root.equalizerFrequencies
                                    customized: !!root.outputProfile?.customized
                                    onCanceled: win.closeSoundProfileEditor()
                                    onApplyRequested: settings => {
                                        if (root.saveCustomSoundProfile(win.editingProfileContext, settings, false))
                                            win.closeSoundProfileEditor();
                                    }
                                    onResetRequested: {
                                        if (root.saveCustomSoundProfile(win.editingProfileContext, null, true))
                                            win.closeSoundProfileEditor();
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
