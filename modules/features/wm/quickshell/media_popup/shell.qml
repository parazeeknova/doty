import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

Scope {
    id: root

    readonly property string commandGroup: Quickshell.env("WABI_MEDIA_GROUP")
    property bool searchOpen: commandGroup.length > 0
    readonly property var themeObject: theme
    property string homeDir: Quickshell.env("HOME")
    property bool isRecording: false
    property int monitorFps: 60
    property var colors: []
    property string screenshotDir: ""
    property string recordingDir: ""
    property var history: []
    property var assets: []
    property var allTags: []
    property string activeHistoryTab: "ALL"
    onActiveHistoryTabChanged: {
        if (activeHistoryTab !== "ALL" && focusSection === sectionHistoryGrid) {
            focusSection = sectionHistory;
            focusIndex = 0;
        }
    }
    property int expandedOcrIndex: -1
    property string filterText: ""
    property string activeTag: ""
    property int expandedAssetId: -1
    property var previewAsset: null
    property string previewOcrText: ""
    property int currentPage: 0
    property string tagDraft: ""
    property var tagSuggestions: []
    property int searchDebounce: 0
    property int focusIndex: 0
    property int focusSection: 6
    readonly property int sectionScreenshots: 0
    readonly property int sectionRecording: 1
    readonly property int sectionColorPicker: 2
    readonly property int sectionOcr: 3
    readonly property int sectionSettings: 4
    readonly property int sectionHistory: 5
    readonly property int sectionHistoryGrid: 6
    readonly property var recordCodecs: ["h264", "hevc", "vp9", "av1"]
    readonly property var recordFpsOptions: ["native", 30, 60, 120]
    readonly property var recordQualityOptions: ["low", "med", "high", "lossless"]
    readonly property var recordPresetOptions: ["ultrafast", "superfast", "veryfast", "fast", "medium", "slow"]

    // Properties for popup behavior
    signal requestClose

    function syncColors() {
        colorModel.clear();
        for (var i = 0; i < root.colors.length; i++) {
            colorModel.append(root.colors[i]);
        }
    }

    function updateStatus() {
        if (statusProc.running)
            return;

        statusProc.running = true;
    }

    function basename(path) {
        if (!path || path.indexOf("/") !== 0)
            return path || "";

        var idx = path.lastIndexOf("/");
        return idx >= 0 ? path.substring(idx + 1) : path;
    }

    function mediaCommand(args) {
        return ["wabi-desktop", "media-status"].concat(args || []);
    }

    property var afterClose: []

    function desktop(...args) {
        if ((args[0] === "capture" && args.length === 2) || (args[0] === "capture" && args[1] !== "ocr") || (args[0] === "record" && args[1] === "start")) {
            afterClose = ["wabi-desktop"].concat(args);
        } else {
            Quickshell.execDetached(["wabi-desktop"].concat(args));
        }
    }

    function startRecording(mode) {
        var args = ["record", "start", mode, "--codec=" + flagsAdapter.recordCodec, "--quality=" + flagsAdapter.recordQuality, "--preset=" + flagsAdapter.recordPreset];
        if (flagsAdapter.recordFps !== "native")
            args.push("--fps=" + flagsAdapter.recordFps);
        if (flagsAdapter.recordAudio)
            args.push("--desktop");
        if (flagsAdapter.recordMic)
            args.push("--mic");
        if (flagsAdapter.recordWebcam)
            args.push("--webcam");
        root.desktop(...args);
    }

    function filteredAssets() {
        var result = [];
        for (var i = 0; i < root.assets.length; i++) {
            var a = root.assets[i];
            if (root.activeTag !== "" && a.tags.indexOf(root.activeTag) === -1)
                continue;

            if (root.filterText !== "") {
                var needle = root.filterText.toLowerCase();
                var hay = (a.source_path + " " + a.tags.join(" ")).toLowerCase();
                if (hay.indexOf(needle) === -1)
                    continue;
            }
            result.push(a);
        }
        return result;
    }

    function refreshTagSuggestions() {
        var q = root.tagDraft.toLowerCase();
        var currentTags = [];
        if (root.expandedAssetId >= 0) {
            for (var i = 0; i < root.assets.length; i++) {
                if (root.assets[i].id === root.expandedAssetId) {
                    currentTags = root.assets[i].tags;
                    break;
                }
            }
        }
        var out = [];
        for (var j = 0; j < root.allTags.length; j++) {
            var name = root.allTags[j].name;
            if (currentTags.indexOf(name) !== -1)
                continue;

            if (q !== "" && name.toLowerCase().indexOf(q) === -1)
                continue;

            out.push(name);
            if (out.length >= 5)
                break;
        }
        root.tagSuggestions = out;
    }

    function assetById(id) {
        for (var i = 0; i < root.assets.length; i++) {
            if (root.assets[i].id === id)
                return root.assets[i];
        }
        return null;
    }

    function closeEditor() {
        root.expandedAssetId = -1;
        root.tagDraft = "";
        root.tagSuggestions = [];
    }

    function closePreview() {
        root.previewAsset = null;
        root.previewOcrText = "";
    }

    function activateFocusItem() {
        if (root.focusSection === root.sectionScreenshots) {
            if (root.focusIndex === 0) {
                root.requestClose();
                root.desktop("capture", "region", "--edit");
            } else if (root.focusIndex === 1) {
                root.requestClose();
                root.desktop("capture", "region", "--copy-only");
            } else if (root.focusIndex === 2) {
                root.requestClose();
                root.desktop("capture", "screen", "--copy-only");
            } else if (root.focusIndex === 3) {
                root.requestClose();
                root.desktop("capture", "screen");
            }
        } else if (root.focusSection === root.sectionRecording) {
            if (root.focusIndex === 0) {
                if (root.isRecording) {
                    root.desktop("record", "stop");
                    root.updateStatus();
                } else {
                    root.requestClose();
                    root.startRecording("region");
                }
            } else if (root.focusIndex === 1 && !root.isRecording) {
                root.requestClose();
                root.startRecording("screen");
            } else if (root.focusIndex === 2 && !root.isRecording) {
                flagsAdapter.recordAudio = !flagsAdapter.recordAudio;
            } else if (root.focusIndex === 3 && !root.isRecording) {
                flagsAdapter.recordMic = !flagsAdapter.recordMic;
            } else if (root.focusIndex === 4 && !root.isRecording) {
                var arr = root.recordFpsOptions;
                var i = arr.indexOf(flagsAdapter.recordFps);
                flagsAdapter.recordFps = arr[(i + 1) % arr.length];
            } else if (root.focusIndex === 5 && !root.isRecording) {
                var arr = root.recordQualityOptions;
                var i = arr.indexOf(flagsAdapter.recordQuality);
                flagsAdapter.recordQuality = arr[(i + 1) % arr.length];
            } else if (root.focusIndex === 6 && !root.isRecording) {
                var arr = root.recordCodecs;
                var i = arr.indexOf(flagsAdapter.recordCodec);
                flagsAdapter.recordCodec = arr[(i + 1) % arr.length];
            } else if (root.focusIndex === 7 && !root.isRecording) {
                var arr = root.recordPresetOptions;
                var i = arr.indexOf(flagsAdapter.recordPreset);
                flagsAdapter.recordPreset = arr[(i + 1) % arr.length];
            } else if (root.focusIndex === 8 && !root.isRecording) {
                flagsAdapter.recordWebcam = !flagsAdapter.recordWebcam;
            }
        } else if (root.focusSection === root.sectionColorPicker) {
            if (root.focusIndex === 0) {
                root.requestClose();
                root.desktop("capture", "color");
            }
        } else if (root.focusSection === root.sectionOcr) {
            if (root.focusIndex === 0) {
                root.requestClose();
                root.desktop("capture", "ocr");
            } else if (root.focusIndex === 1) {
                ocrImagePickerProc.running = true;
            }
        } else if (root.focusSection === root.sectionSettings) {
            targetDirHeader.expanded = !targetDirHeader.expanded;
        } else if (root.focusSection === root.sectionHistory) {
            if (root.focusIndex === 0) {
                root.activeHistoryTab = "ALL";
                root.closeEditor();
            } else if (root.focusIndex === 1) {
                root.activeHistoryTab = "OCR";
                root.closeEditor();
            } else if (root.focusIndex === 2) {
                Quickshell.execDetached(root.mediaCommand(["clear-all"]));
                root.closeEditor();
                root.updateStatus();
            }
        } else if (root.focusSection === root.sectionHistoryGrid) {
            var assetsOnPage = root.filteredAssets().slice(root.currentPage * 20, (root.currentPage + 1) * 20);
            if (root.focusIndex >= 0 && root.focusIndex < assetsOnPage.length) {
                var asset = assetsOnPage[root.focusIndex];
                if (!asset.deleted) {
                    Quickshell.execDetached(["sh", "-c", "echo -n '" + asset.source_path + "' | wl-copy && notify-send -t 1000 -a 'Media' 'Copied path to clipboard'"]);
                    root.closePreview();
                    root.requestClose();
                }
            }
        }
    }

    function maxFocusIndex() {
        if (root.focusSection === root.sectionScreenshots)
            return 3;

        if (root.focusSection === root.sectionRecording)
            return root.isRecording ? 0 : 8;

        if (root.focusSection === root.sectionColorPicker)
            return 0;

        if (root.focusSection === root.sectionOcr)
            return 1;

        if (root.focusSection === root.sectionSettings)
            return 0;

        if (root.focusSection === root.sectionHistory)
            return 2;

        if (root.focusSection === root.sectionHistoryGrid) {
            var count = root.filteredAssets().slice(root.currentPage * 20, (root.currentPage + 1) * 20).length;
            return count > 0 ? count - 1 : 0;
        }

        return 0;
    }

    function focusBorderColor(section, index) {
        return (root.focusSection === section && root.focusIndex === index) ? theme.accent : "#504945";
    }

    function commitTagDraft(tagName) {
        if (root.expandedAssetId < 0)
            return;

        var asset = root.assetById(root.expandedAssetId);
        if (!asset)
            return;

        var name = (tagName || root.tagDraft).trim();
        if (name === "")
            return;

        var newTags = asset.tags.slice();
        if (newTags.indexOf(name) === -1)
            newTags.push(name);

        Quickshell.execDetached(root.mediaCommand(["set-tags", asset.id.toString(), newTags.join(",")]));
        root.tagDraft = "";
        root.refreshTagSuggestions();
        root.updateStatus();
    }

    function removeTagFromAsset(asset, tagName) {
        var newTags = [];
        for (var i = 0; i < asset.tags.length; i++) {
            if (asset.tags[i] !== tagName)
                newTags.push(asset.tags[i]);
        }
        Quickshell.execDetached(root.mediaCommand(["set-tags", asset.id.toString(), newTags.join(",")]));
        root.updateStatus();
    }

    function purgeAsset(asset) {
        Quickshell.execDetached(root.mediaCommand(["remove-asset", asset.id.toString()]));
        if (root.expandedAssetId === asset.id)
            root.closeEditor();

        root.updateStatus();
    }

    onFilterTextChanged: {
        currentPage = 0;
        closePreview();
    }
    onActiveTagChanged: {
        currentPage = 0;
        closePreview();
    }
    onAssetsChanged: {
        currentPage = 0;
        closePreview();
    }
    Component.onCompleted: {
        updateStatus();
    }

    ListModel {
        id: colorModel
    }

    Theme {
        id: theme
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        target: "media_popup"
    }

    // Persistent toggle flags (auto-saved to flags.json)
    FileView {
        id: flagsFile

        path: root.homeDir + "/.config/quickshell/media_popup/flags.json"
        watchChanges: true
        onFileChanged: reload()
        onAdapterUpdated: writeAdapter()

        JsonAdapter {
            id: flagsAdapter

            property bool recordAudio: false
            property bool recordMic: false
            property bool recordWebcam: false
            property string recordCodec: "h264"
            property var recordFps: "native"
            property string recordQuality: "med"
            property string recordPreset: "fast"
        }
    }

    // Process to run the Rust helper and retrieve JSON status
    Process {
        id: statusProc

        command: root.mediaCommand()
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                var txt = this.text.trim();
                if (txt === "")
                    return;

                try {
                    var data = JSON.parse(txt);
                    root.isRecording = data.is_recording;
                    root.screenshotDir = data.screenshot_dir;
                    root.recordingDir = data.recording_dir;
                    root.history = data.history || [];
                    var rawAssets = data.assets || [];
                    for (var i = 0; i < rawAssets.length; i++) {
                        if (!rawAssets[i].tags) {
                            rawAssets[i].tags = [];
                        }
                    }
                    root.assets = rawAssets;
                    root.allTags = data.tags || [];
                    root.colors = data.colors || [];
                    root.syncColors();
                    if (data.monitor_fps)
                        root.monitorFps = data.monitor_fps;
                } catch (e) {
                    console.log("Failed to parse media status JSON: " + e + " | Content: '" + txt + "'");
                }
            }
        }
    }

    // FileView watches a ping file; any change triggers an instant status refresh
    FileView {
        id: pingFile

        path: root.homeDir + "/.config/quickshell/media_popup/ping.txt"
        watchChanges: true
        onFileChanged: updateStatus()
    }

    // Lightweight recording-status poller (pgrep only, no DB)
    Process {
        id: recordingStatusProc

        command: ["wabi-desktop", "record", "status"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                var txt = this.text.trim();
                if (txt === "")
                    return;

                try {
                    var data = JSON.parse(txt);
                    if (data.is_recording !== undefined)
                        root.isRecording = data.is_recording;
                } catch (e) {}
            }
        }
    }

    Timer {
        id: refreshTimer

        interval: 1000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            if (!recordingStatusProc.running)
                recordingStatusProc.running = true;
        }
    }

    // Process to browse target directory
    Process {
        id: browseScreenshotProc

        command: ["zenity", "--file-selection", "--directory", "--title=Select Screenshot Directory"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                var path = this.text.trim();
                if (path !== "") {
                    Quickshell.execDetached(root.mediaCommand(["set-screenshot-dir", path]));
                    updateStatus();
                }
            }
        }
    }

    Process {
        id: browseRecordingProc

        command: ["zenity", "--file-selection", "--directory", "--title=Select Recording Directory"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                var path = this.text.trim();
                if (path !== "") {
                    Quickshell.execDetached(root.mediaCommand(["set-recording-dir", path]));
                    updateStatus();
                }
            }
        }
    }

    Process {
        id: ocrImagePickerProc

        command: ["zenity", "--file-selection", "--file-filter=Images | *.png *.jpg *.jpeg *.webp", "--title=Select Image for OCR"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                var file = this.text.trim();
                if (file !== "")
                    root.desktop("capture", "ocr", file);
            }
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                // (Auto-close removed: popup stays open until Esc or close button.)

                id: win

                required property var modelData
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: 240
                readonly property int cardHeight: mainLayout.implicitHeight + 12
                property real animSlideX: -240
                property real animSlideY: -360
                property real animProgress: 0
                property real animOpacity: 0

                function setSearchOpen(open) {
                    root.searchOpen = open;
                    if (open)
                        commandSearch.focusSearch();
                    else
                        mainContainer.forceActiveFocus();
                }

                function closePopup() {
                    if (isClosing)
                        return;

                    isClosing = true;
                    exitAnim.start();
                }

                Component.onCompleted: {
                    root.updateStatus();
                    win.animSlideX = -win.cardWidth;
                    win.animSlideY = -Math.max(120, win.cardHeight);
                    introAnim.start();
                    if (root.searchOpen)
                        commandSearch.focusSearch();
                    else
                        mainContainer.forceActiveFocus();
                }
                screen: modelData
                color: "transparent"
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: true
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
                implicitWidth: cardWidth + 1
                implicitHeight: theme.floatingMode ? (cardHeight + 1) : (cardHeight + 2 * endStub)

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

                // Slide-in + fade-in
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
                        from: 0
                        to: 1
                        duration: 140
                        easing.type: Easing.OutCubic
                    }
                }

                // Slide-out + fade-out
                ParallelAnimation {
                    id: exitAnim

                    onStopped: {
                        win.visible = false;
                        if (root.afterClose.length) {
                            Quickshell.execDetached(root.afterClose);
                            root.afterClose = [];
                        }
                        Qt.quit();
                    }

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
                    y: theme.floatingMode ? 1 : win.endStub
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Rectangle {
                        id: mainContainer
                        x: theme.floatingMode ? 0 : (win.animSlideX - 1)
                        y: theme.floatingMode ? (win.animSlideY - 1) : 0
                        width: parent.width + (theme.floatingMode ? 0 : 1)
                        height: parent.height + (theme.floatingMode ? 1 : 0)
                        opacity: win.animOpacity
                        color: theme.popupBgColor // Matching background color of other popups
                        border.width: 1
                        border.color: (root.previewAsset !== null || root.previewOcrText !== "") ? "#504945" : theme.accent
                        radius: 0
                        antialiasing: false
                        focus: true
                        Keys.onPressed: event => {
                            if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_K) {
                                win.setSearchOpen(!root.searchOpen);
                                event.accepted = true;
                                return;
                            }

                            if (root.previewAsset !== null || root.previewOcrText !== "") {
                                if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q) {
                                    root.closePreview();
                                    event.accepted = true;
                                }
                                return;
                            }
                            if (event.key === Qt.Key_Escape) {
                                win.closePopup();
                                event.accepted = true;
                                return;
                            }
                            if (event.key === Qt.Key_Tab) {
                                var numSections = (root.activeHistoryTab === "ALL") ? 7 : 6;
                                root.focusSection = (root.focusSection + 1) % numSections;
                                root.focusIndex = 0;
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Backtab) {
                                var numSections = (root.activeHistoryTab === "ALL") ? 7 : 6;
                                root.focusSection = (root.focusSection + numSections - 1) % numSections;
                                root.focusIndex = 0;
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down) {
                                if (root.focusSection === root.sectionHistoryGrid) {
                                    var max = maxFocusIndex();
                                    if (root.focusIndex + 4 <= max) {
                                        root.focusIndex += 4;
                                    }
                                } else {
                                    var max = maxFocusIndex();
                                    if (root.focusIndex < max)
                                        root.focusIndex++;
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up) {
                                if (root.focusSection === root.sectionHistoryGrid) {
                                    if (root.focusIndex >= 4) {
                                        root.focusIndex -= 4;
                                    }
                                } else {
                                    if (root.focusIndex > 0)
                                        root.focusIndex--;
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Right) {
                                var max = maxFocusIndex();
                                if (root.focusIndex < max)
                                    root.focusIndex++;
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Left) {
                                if (root.focusIndex > 0)
                                    root.focusIndex--;
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Delete) {
                                if (root.focusSection === root.sectionHistoryGrid) {
                                    var assetsOnPage = root.filteredAssets().slice(root.currentPage * 20, (root.currentPage + 1) * 20);
                                    if (root.focusIndex >= 0 && root.focusIndex < assetsOnPage.length) {
                                        root.purgeAsset(assetsOnPage[root.focusIndex]);
                                        event.accepted = true;
                                    }
                                }
                            } else if (event.key === Qt.Key_Space) {
                                if (root.focusSection === root.sectionHistoryGrid) {
                                    var assetsOnPage = root.filteredAssets().slice(root.currentPage * 20, (root.currentPage + 1) * 20);
                                    if (root.focusIndex >= 0 && root.focusIndex < assetsOnPage.length) {
                                        root.previewAsset = assetsOnPage[root.focusIndex];
                                        event.accepted = true;
                                        return;
                                    }
                                }
                                activateFocusItem();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                activateFocusItem();
                                event.accepted = true;
                            }
                        }
                        Component.onCompleted: {
                            forceActiveFocus();
                        }

                        Connections {
                            target: root
                            function onPreviewAssetChanged() {
                                if (root.previewAsset === null && root.previewOcrText === "") {
                                    mainContainer.forceActiveFocus();
                                }
                            }
                            function onPreviewOcrTextChanged() {
                                if (root.previewAsset === null && root.previewOcrText === "") {
                                    mainContainer.forceActiveFocus();
                                }
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            propagateComposedEvents: true
                            onPressed: function (mouse) {
                                root.closePreview();
                                mouse.accepted = false;
                            }
                        }

                        HyprlandFocusGrab {
                            active: !win.isClosing
                            windows: (root.previewAsset !== null || root.previewOcrText !== "") && previewLoader.item ? [win, previewLoader.item] : [win]
                            onCleared: win.closePopup()
                        }

                        Column {
                            id: mainLayout

                            opacity: (root.previewAsset !== null || root.previewOcrText !== "") ? 0.65 : 1
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.margins: 8
                            spacing: 6

                            RowLayout {
                                width: parent.width
                                spacing: 6

                                Text {
                                    Layout.fillWidth: true
                                    text: "Media Actions"
                                    color: theme.accent
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 10
                                    font.bold: true
                                }

                                Text {
                                    text: "✕"
                                    color: closeButton.containsMouse ? theme.error : theme.fg_light
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 10

                                    MouseArea {
                                        id: closeButton
                                        anchors.fill: parent
                                        anchors.margins: -3
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: win.closePopup()
                                    }
                                }
                            }

                            CommandActions {
                                id: commandSearch
                                width: parent.width
                                theme: root.themeObject
                                expanded: root.searchOpen
                                initialGroup: root.commandGroup
                                onOpened: win.setSearchOpen(true)
                                onChosen: command => {
                                    root.afterClose = ["wabi-desktop", "menu", "run-action", command];
                                    win.closePopup();
                                }
                                onDismissed: win.setSearchOpen(false)
                            }

                            // SCREENSHOTS SECTION
                            Column {
                                width: parent.width
                                spacing: 3

                                Text {
                                    text: "Screenshots"
                                    color: "#a89984"
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                }

                                Row {
                                    width: parent.width
                                    spacing: 4

                                    // Area (Edit)
                                    Rectangle {
                                        width: (parent.width - 12) / 4
                                        height: 38
                                        color: theme.bg_light
                                        border.width: 1
                                        border.color: focusBorderColor(root.sectionScreenshots, 0)

                                        Column {
                                            anchors.centerIn: parent
                                            spacing: 2

                                            Text {
                                                text: "󰆞"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 12
                                                anchors.horizontalCenter: parent.horizontalCenter
                                            }

                                            Text {
                                                text: "Area (Ed)"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                anchors.horizontalCenter: parent.horizontalCenter
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = theme.accent
                                            onExited: parent.border.color = "#504945"
                                            onClicked: {
                                                win.closePopup();
                                                root.desktop("capture", "region", "--edit");
                                            }
                                        }
                                    }

                                    // Area (Clip)
                                    Rectangle {
                                        width: (parent.width - 12) / 4
                                        height: 38
                                        color: theme.bg_light
                                        border.width: 1
                                        border.color: focusBorderColor(root.sectionScreenshots, 1)

                                        Column {
                                            anchors.centerIn: parent
                                            spacing: 2

                                            Text {
                                                text: "󰹑"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 12
                                                anchors.horizontalCenter: parent.horizontalCenter
                                            }

                                            Text {
                                                text: "Area (Cl)"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                anchors.horizontalCenter: parent.horizontalCenter
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = theme.accent
                                            onExited: parent.border.color = "#504945"
                                            onClicked: {
                                                win.closePopup();
                                                root.desktop("capture", "region", "--copy-only");
                                            }
                                        }
                                    }

                                    // Full (Clip)
                                    Rectangle {
                                        width: (parent.width - 12) / 4
                                        height: 38
                                        color: theme.bg_light
                                        border.width: 1
                                        border.color: focusBorderColor(root.sectionScreenshots, 2)

                                        Column {
                                            anchors.centerIn: parent
                                            spacing: 2

                                            Text {
                                                text: "󰉉"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 12
                                                anchors.horizontalCenter: parent.horizontalCenter
                                            }

                                            Text {
                                                text: "Full (Cl)"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                anchors.horizontalCenter: parent.horizontalCenter
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = theme.accent
                                            onExited: parent.border.color = "#504945"
                                            onClicked: {
                                                win.closePopup();
                                                root.desktop("capture", "screen", "--copy-only");
                                            }
                                        }
                                    }

                                    // Full (File)
                                    Rectangle {
                                        width: (parent.width - 12) / 4
                                        height: 38
                                        color: theme.bg_light
                                        border.width: 1
                                        border.color: focusBorderColor(root.sectionScreenshots, 3)

                                        Column {
                                            anchors.centerIn: parent
                                            spacing: 2

                                            Text {
                                                text: "󰄀"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 12
                                                anchors.horizontalCenter: parent.horizontalCenter
                                            }

                                            Text {
                                                text: "Full (Fi)"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                anchors.horizontalCenter: parent.horizontalCenter
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = theme.accent
                                            onExited: parent.border.color = "#504945"
                                            onClicked: {
                                                win.closePopup();
                                                root.desktop("capture", "screen");
                                            }
                                        }
                                    }
                                }
                            }

                            // SCREEN RECORDING SECTION
                            Column {
                                width: parent.width
                                spacing: 3

                                Text {
                                    text: "Screen Recording"
                                    color: "#a89984"
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                }

                                Row {
                                    width: parent.width
                                    spacing: 4

                                    // Screen Record Area / Stop
                                    Rectangle {
                                        width: root.isRecording ? parent.width : (parent.width - 4) / 2
                                        height: 18
                                        color: root.isRecording ? "#80cc241d" : theme.bg_light
                                        border.width: 1
                                        border.color: root.isRecording ? theme.error : focusBorderColor(root.sectionRecording, 0)

                                        Text {
                                            anchors.centerIn: parent
                                            text: root.isRecording ? "󰻃 Stop Recording" : "󰑋 Rec Area"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: {
                                                if (!root.isRecording)
                                                    parent.border.color = theme.accent;
                                            }
                                            onExited: {
                                                if (!root.isRecording)
                                                    parent.border.color = "#504945";
                                            }
                                            onClicked: {
                                                if (root.isRecording) {
                                                    root.desktop("record", "stop");
                                                    root.updateStatus();
                                                } else {
                                                    win.closePopup();
                                                    root.startRecording("region");
                                                }
                                            }
                                        }
                                    }

                                    // Record Full (only visible if not recording)
                                    Rectangle {
                                        width: (parent.width - 4) / 2
                                        height: 18
                                        color: theme.bg_light
                                        border.width: 1
                                        border.color: focusBorderColor(root.sectionRecording, 1)
                                        visible: !root.isRecording

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰕧 Rec Fullscreen"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = theme.accent
                                            onExited: parent.border.color = "#504945"
                                            onClicked: {
                                                win.closePopup();
                                                root.startRecording("screen");
                                            }
                                        }
                                    }
                                }

                                // Recording sources
                                Row {
                                    width: parent.width
                                    spacing: 4
                                    visible: !root.isRecording

                                    Rectangle {
                                        width: (parent.width - 8) / 3
                                        height: 18
                                        color: flagsAdapter.recordAudio ? "#504945" : theme.bg_light
                                        border.width: 1
                                        border.color: flagsAdapter.recordAudio ? "#fe8019" : focusBorderColor(root.sectionRecording, 2)

                                        Text {
                                            anchors.centerIn: parent
                                            text: (flagsAdapter.recordAudio ? "󰕾 " : "󰖁 ") + "System Audio"
                                            color: flagsAdapter.recordAudio ? "#fe8019" : "#a89984"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = flagsAdapter.recordAudio ? "#fe8019" : theme.accent
                                            onExited: parent.border.color = flagsAdapter.recordAudio ? "#fe8019" : "#504945"
                                            onClicked: flagsAdapter.recordAudio = !flagsAdapter.recordAudio
                                        }
                                    }

                                    Rectangle {
                                        width: (parent.width - 8) / 3
                                        height: 18
                                        color: flagsAdapter.recordMic ? "#504945" : theme.bg_light
                                        border.width: 1
                                        border.color: flagsAdapter.recordMic ? "#fe8019" : focusBorderColor(root.sectionRecording, 3)

                                        Text {
                                            anchors.centerIn: parent
                                            text: (flagsAdapter.recordMic ? "󰍬 " : "󰍭 ") + "Microphone"
                                            color: flagsAdapter.recordMic ? "#fe8019" : "#a89984"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = flagsAdapter.recordMic ? "#fe8019" : theme.accent
                                            onExited: parent.border.color = flagsAdapter.recordMic ? "#fe8019" : "#504945"
                                            onClicked: flagsAdapter.recordMic = !flagsAdapter.recordMic
                                        }
                                    }
                                    Rectangle {
                                        width: (parent.width - 8) / 3
                                        height: 18
                                        color: flagsAdapter.recordWebcam ? "#504945" : theme.bg_light
                                        border.width: 1
                                        border.color: flagsAdapter.recordWebcam ? "#fe8019" : focusBorderColor(root.sectionRecording, 8)

                                        Text {
                                            anchors.centerIn: parent
                                            text: "Webcam"
                                            color: flagsAdapter.recordWebcam ? "#fe8019" : "#a89984"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = flagsAdapter.recordWebcam ? "#fe8019" : theme.accent
                                            onExited: parent.border.color = flagsAdapter.recordWebcam ? "#fe8019" : "#504945"
                                            onClicked: flagsAdapter.recordWebcam = !flagsAdapter.recordWebcam
                                        }
                                    }
                                }

                                // Recording options: 2x2 grid
                                GridLayout {
                                    width: parent.width
                                    columns: 2
                                    columnSpacing: 6
                                    rowSpacing: 2
                                    visible: !root.isRecording

                                    Rectangle {
                                        id: fpsRect
                                        Layout.preferredWidth: fpsText.implicitWidth + 8
                                        Layout.preferredHeight: 14
                                        Layout.alignment: Qt.AlignLeft
                                        color: (root.focusSection === root.sectionRecording && root.focusIndex === 4) ? theme.bg_light : "transparent"
                                        border.width: 1
                                        border.color: (root.focusSection === root.sectionRecording && root.focusIndex === 4) ? theme.accent : "transparent"
                                        radius: 2

                                        Text {
                                            id: fpsText

                                            anchors.centerIn: parent
                                            text: "󰈐 FPS: " + (flagsAdapter.recordFps === "native" ? "native (" + root.monitorFps + ")" : flagsAdapter.recordFps)
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                var arr = root.recordFpsOptions;
                                                var i = arr.indexOf(flagsAdapter.recordFps);
                                                flagsAdapter.recordFps = arr[(i + 1) % arr.length];
                                            }
                                        }
                                    }

                                    Rectangle {
                                        id: qualityRect
                                        Layout.preferredWidth: qualityText.implicitWidth + 8
                                        Layout.preferredHeight: 14
                                        Layout.alignment: Qt.AlignLeft
                                        color: (root.focusSection === root.sectionRecording && root.focusIndex === 5) ? theme.bg_light : "transparent"
                                        border.width: 1
                                        border.color: (root.focusSection === root.sectionRecording && root.focusIndex === 5) ? theme.accent : "transparent"
                                        radius: 2

                                        Text {
                                            id: qualityText

                                            anchors.centerIn: parent
                                            text: "󰊢 Quality: " + flagsAdapter.recordQuality
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                var arr = root.recordQualityOptions;
                                                var i = arr.indexOf(flagsAdapter.recordQuality);
                                                flagsAdapter.recordQuality = arr[(i + 1) % arr.length];
                                            }
                                        }
                                    }

                                    Rectangle {
                                        id: codecRect
                                        Layout.preferredWidth: codecText.implicitWidth + 8
                                        Layout.preferredHeight: 14
                                        Layout.alignment: Qt.AlignLeft
                                        color: (root.focusSection === root.sectionRecording && root.focusIndex === 6) ? theme.bg_light : "transparent"
                                        border.width: 1
                                        border.color: (root.focusSection === root.sectionRecording && root.focusIndex === 6) ? theme.accent : "transparent"
                                        radius: 2

                                        Text {
                                            id: codecText

                                            anchors.centerIn: parent
                                            text: "󰈙 Codec: " + flagsAdapter.recordCodec
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                var arr = root.recordCodecs;
                                                var i = arr.indexOf(flagsAdapter.recordCodec);
                                                flagsAdapter.recordCodec = arr[(i + 1) % arr.length];
                                            }
                                        }
                                    }

                                    Rectangle {
                                        id: presetRect
                                        Layout.preferredWidth: presetText.implicitWidth + 8
                                        Layout.preferredHeight: 14
                                        Layout.alignment: Qt.AlignLeft
                                        color: (root.focusSection === root.sectionRecording && root.focusIndex === 7) ? theme.bg_light : "transparent"
                                        border.width: 1
                                        border.color: (root.focusSection === root.sectionRecording && root.focusIndex === 7) ? theme.accent : "transparent"
                                        radius: 2

                                        Text {
                                            id: presetText

                                            anchors.centerIn: parent
                                            text: "󰓣 Preset: " + flagsAdapter.recordPreset
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                var arr = root.recordPresetOptions;
                                                var i = arr.indexOf(flagsAdapter.recordPreset);
                                                flagsAdapter.recordPreset = arr[(i + 1) % arr.length];
                                            }
                                        }
                                    }
                                }

                                // COLOR PICKER + HISTORY
                                Column {
                                    width: parent.width
                                    spacing: 3
                                    visible: !root.isRecording

                                    RowLayout {
                                        width: parent.width
                                        spacing: 4

                                        Text {
                                            text: "Color Picker"
                                            color: "#a89984"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true
                                            Layout.alignment: Qt.AlignVCenter
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                            height: 1
                                        }

                                        Item {
                                            id: refreshBtn

                                            implicitWidth: refreshText.implicitWidth + 6
                                            implicitHeight: refreshText.implicitHeight + 4
                                            Layout.alignment: Qt.AlignVCenter

                                            Text {
                                                id: refreshText

                                                anchors.centerIn: parent
                                                text: "↻"
                                                color: "#928374"
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 9
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onEntered: refreshText.color = theme.accent
                                                onExited: refreshText.color = "#928374"
                                                onClicked: {
                                                    root.updateStatus();
                                                }
                                            }
                                        }

                                        Item {
                                            id: clearBtn

                                            visible: root.colors.length > 0
                                            implicitWidth: clearText.implicitWidth + 6
                                            implicitHeight: clearText.implicitHeight + 4
                                            Layout.alignment: Qt.AlignVCenter

                                            Text {
                                                id: clearText

                                                anchors.centerIn: parent
                                                text: "clear"
                                                color: "#928374"
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onEntered: clearText.color = theme.error
                                                onExited: clearText.color = "#928374"
                                                onClicked: {
                                                    Quickshell.execDetached(root.mediaCommand(["clear-colors"]));
                                                    root.updateStatus();
                                                }
                                            }
                                        }
                                    }

                                    Row {
                                        width: parent.width
                                        spacing: 4

                                        // Square Pick Color button
                                        Rectangle {
                                            width: 24
                                            height: 24
                                            color: theme.bg_light
                                            border.width: 1
                                            border.color: focusBorderColor(root.sectionColorPicker, 0)
                                            radius: 2

                                            Text {
                                                anchors.centerIn: parent
                                                text: "󰏘"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 12
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onEntered: parent.border.color = theme.accent
                                                onExited: parent.border.color = "#504945"
                                                onClicked: {
                                                    root.requestClose();
                                                    root.desktop("capture", "color");
                                                }
                                            }
                                        }

                                        // Color history swatches
                                        ListView {
                                            width: parent.width - 28
                                            height: 24
                                            orientation: ListView.Horizontal
                                            spacing: 4
                                            clip: true
                                            interactive: false
                                            model: colorModel

                                            delegate: Item {
                                                id: colorDelegate

                                                required property var modelData
                                                property string hex: modelData ? modelData.hex : ""
                                                property int colorId: modelData ? modelData.id : -1

                                                width: 24
                                                height: 24

                                                Rectangle {
                                                    id: swatch

                                                    anchors.fill: parent
                                                    radius: 2
                                                    color: colorDelegate.hex
                                                    border.width: 1
                                                    border.color: "#504945"
                                                }

                                                Rectangle {
                                                    id: hoverRing

                                                    anchors.fill: swatch
                                                    anchors.margins: -2
                                                    color: "transparent"
                                                    border.width: 1
                                                    border.color: "transparent"
                                                    radius: 3
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onEntered: hoverRing.border.color = theme.accent
                                                    onExited: hoverRing.border.color = "transparent"
                                                    onClicked: {
                                                        Quickshell.execDetached(["wl-copy", colorDelegate.hex]);
                                                    }
                                                    onPressAndHold: {
                                                        Quickshell.execDetached(root.mediaCommand(["remove-color", String(colorDelegate.colorId)]));
                                                        root.updateStatus();
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    Text {
                                        visible: root.colors.length === 0
                                        text: "no colors picked yet"
                                        color: "#928374"
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 7
                                        font.italic: true
                                    }
                                }
                            }

                            // OCR TEXT EXTRACTION SECTION
                            Column {
                                width: parent.width
                                spacing: 3

                                Text {
                                    text: "OCR Text Extraction"
                                    color: "#a89984"
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 8
                                    font.bold: true
                                }

                                Row {
                                    width: parent.width
                                    spacing: 4

                                    // OCR Area
                                    Rectangle {
                                        width: (parent.width - 4) / 2
                                        height: 18
                                        color: theme.bg_light
                                        border.width: 1
                                        border.color: focusBorderColor(root.sectionOcr, 0)

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰙎 OCR Area"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = theme.accent
                                            onExited: parent.border.color = "#504945"
                                            onClicked: {
                                                win.closePopup();
                                                root.desktop("capture", "ocr");
                                            }
                                        }
                                    }

                                    // OCR Image File
                                    Rectangle {
                                        width: (parent.width - 4) / 2
                                        height: 18
                                        color: theme.bg_light
                                        border.width: 1
                                        border.color: focusBorderColor(root.sectionOcr, 1)

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰉋 OCR Image File"
                                            color: theme.accent
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: parent.border.color = theme.accent
                                            onExited: parent.border.color = "#504945"
                                            onClicked: {
                                                ocrImagePickerProc.running = true;
                                            }
                                        }
                                    }
                                }
                            }

                            // SETTINGS SECTION
                            Column {
                                width: parent.width
                                spacing: 3

                                Item {
                                    id: targetDirHeader

                                    property bool expanded: false

                                    width: parent.width
                                    height: 14

                                    Text {
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "Target Directory  " + (targetDirHeader.expanded ? "v" : ">")
                                        color: root.focusSection === root.sectionSettings ? theme.accent : "#a89984"
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8
                                        font.bold: true
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: targetDirHeader.expanded = !targetDirHeader.expanded
                                    }
                                }

                                Column {
                                    width: parent.width
                                    spacing: 3
                                    clip: true
                                    height: targetDirHeader.expanded ? implicitHeight : 0
                                    opacity: targetDirHeader.expanded ? 1 : 0

                                    // Screenshot location
                                    Row {
                                        width: parent.width
                                        spacing: 4

                                        Text {
                                            text: "Screenshot:"
                                            color: "#a89984"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 7
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: 50
                                        }

                                        Rectangle {
                                            id: scrBox

                                            property bool editing: false
                                            property alias editText: scrInput.text

                                            width: parent.width - 74
                                            height: 18
                                            color: "transparent"

                                            Text {
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                anchors.leftMargin: 2
                                                anchors.rightMargin: 2
                                                visible: !scrBox.editing
                                                text: root.screenshotDir
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                elide: Text.ElideRight
                                                verticalAlignment: Text.AlignVCenter
                                            }

                                            TextInput {
                                                id: scrInput

                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                anchors.bottom: parent.bottom
                                                anchors.leftMargin: 2
                                                anchors.rightMargin: 2
                                                visible: scrBox.editing
                                                verticalAlignment: TextInput.AlignVCenter
                                                text: root.screenshotDir
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                selectByMouse: true
                                                onAccepted: {
                                                    Quickshell.execDetached(root.mediaCommand(["set-screenshot-dir", text]));
                                                    scrBox.editing = false;
                                                    root.updateStatus();
                                                }
                                                onActiveFocusChanged: {
                                                    if (!activeFocus)
                                                        scrBox.editing = false;
                                                }
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                enabled: !scrBox.editing
                                                cursorShape: Qt.IBeamCursor
                                                onClicked: {
                                                    scrInput.text = root.screenshotDir;
                                                    scrBox.editing = true;
                                                    scrInput.forceActiveFocus();
                                                    scrInput.selectAll();
                                                }
                                            }

                                            Rectangle {
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.bottom: parent.bottom
                                                height: 1
                                                color: theme.bg_light
                                            }
                                        }

                                        Rectangle {
                                            width: 20
                                            height: 18
                                            color: "transparent"
                                            border.width: 0

                                            Text {
                                                anchors.centerIn: parent
                                                text: "󰉋"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: browseScreenshotProc.running = true
                                            }
                                        }
                                    }

                                    // Recording location
                                    Row {
                                        width: parent.width
                                        spacing: 4

                                        Text {
                                            text: "Recording:"
                                            color: "#a89984"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 7
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: 50
                                        }

                                        Rectangle {
                                            id: recBox

                                            property bool editing: false
                                            property alias editText: recInput.text

                                            width: parent.width - 74
                                            height: 18
                                            color: "transparent"

                                            Text {
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                anchors.leftMargin: 2
                                                anchors.rightMargin: 2
                                                visible: !recBox.editing
                                                text: root.recordingDir
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                elide: Text.ElideRight
                                                verticalAlignment: Text.AlignVCenter
                                            }

                                            TextInput {
                                                id: recInput

                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                anchors.bottom: parent.bottom
                                                anchors.leftMargin: 2
                                                anchors.rightMargin: 2
                                                visible: recBox.editing
                                                verticalAlignment: TextInput.AlignVCenter
                                                text: root.recordingDir
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 7
                                                selectByMouse: true
                                                onAccepted: {
                                                    Quickshell.execDetached(root.mediaCommand(["set-recording-dir", text]));
                                                    recBox.editing = false;
                                                    root.updateStatus();
                                                }
                                                onActiveFocusChanged: {
                                                    if (!activeFocus)
                                                        recBox.editing = false;
                                                }
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                enabled: !recBox.editing
                                                cursorShape: Qt.IBeamCursor
                                                onClicked: {
                                                    recInput.text = root.recordingDir;
                                                    recBox.editing = true;
                                                    recInput.forceActiveFocus();
                                                    recInput.selectAll();
                                                }
                                            }

                                            Rectangle {
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.bottom: parent.bottom
                                                height: 1
                                                color: theme.bg_light
                                            }
                                        }

                                        Rectangle {
                                            width: 20
                                            height: 18
                                            color: "transparent"
                                            border.width: 0

                                            Text {
                                                anchors.centerIn: parent
                                                text: "󰉋"
                                                color: theme.accent
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: browseRecordingProc.running = true
                                            }
                                        }
                                    }

                                    Behavior on height {
                                        NumberAnimation {
                                            duration: 180
                                            easing.type: Easing.InOutQuad
                                        }
                                    }

                                    Behavior on opacity {
                                        NumberAnimation {
                                            duration: 180
                                            easing.type: Easing.InOutQuad
                                        }
                                    }
                                }
                            }

                            // Separator before history
                            Rectangle {
                                width: parent.width
                                height: 1
                                color: theme.accent
                                opacity: 0.15
                            }

                            // HISTORY SECTION
                            Column {
                                width: parent.width
                                spacing: 4

                                Item {
                                    width: parent.width
                                    height: 12

                                    Row {
                                        anchors.left: parent.left
                                        spacing: 8

                                        Text {
                                            text: "Asset history"
                                            color: root.focusSection === root.sectionHistory && root.focusIndex === 0 ? theme.accent : (root.activeHistoryTab === "ALL" ? theme.accent : "#928374")
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: root.activeHistoryTab === "ALL"

                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: {
                                                    root.activeHistoryTab = "ALL";
                                                    root.closeEditor();
                                                }
                                            }
                                        }

                                        Text {
                                            text: "OCR history"
                                            color: root.focusSection === root.sectionHistory && root.focusIndex === 1 ? theme.accent : (root.activeHistoryTab === "OCR" ? theme.accent : "#928374")
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: root.activeHistoryTab === "OCR"

                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: {
                                                    root.activeHistoryTab = "OCR";
                                                    root.closeEditor();
                                                }
                                            }
                                        }
                                    }

                                    Text {
                                        anchors.right: parent.right
                                        text: "clear"
                                        color: root.focusSection === root.sectionHistory && root.focusIndex === 2 ? theme.error : "#928374"
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 8

                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: {
                                                Quickshell.execDetached(root.mediaCommand(["clear-all"]));
                                                root.closeEditor();
                                                root.updateStatus();
                                            }
                                        }
                                    }
                                }

                                // ALL tab: filter bar + asset grid
                                Column {
                                    width: parent.width
                                    spacing: 4
                                    visible: root.activeHistoryTab === "ALL"

                                    // Filter bar
                                    Column {
                                        width: parent.width
                                        spacing: 3

                                        // Search input
                                        Rectangle {
                                            width: parent.width
                                            height: 16
                                            color: "transparent"

                                            TextField {
                                                id: searchField

                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                anchors.bottom: parent.bottom
                                                anchors.leftMargin: 2
                                                anchors.rightMargin: 2
                                                background: null
                                                color: theme.accent
                                                placeholderText: "search filename or tag"
                                                placeholderTextColor: "#928374"
                                                font.family: "FiraCode Nerd Font"
                                                font.pixelSize: 8
                                                verticalAlignment: TextInput.AlignVCenter
                                                text: root.filterText
                                                onTextChanged: root.filterText = text
                                                Keys.onEscapePressed: {
                                                    text = "";
                                                    root.filterText = "";
                                                }
                                            }

                                            Rectangle {
                                                anchors.left: parent.left
                                                anchors.right: parent.right
                                                anchors.bottom: parent.bottom
                                                height: 1
                                                color: theme.bg_light
                                            }
                                        }

                                        // Tag chip row
                                        Flow {
                                            width: parent.width
                                            spacing: 3

                                            Repeater {
                                                model: root.allTags.slice(0, 8)

                                                delegate: Rectangle {
                                                    height: 12
                                                    width: chipText.implicitWidth + 10
                                                    color: root.activeTag === modelData.name ? theme.accent : theme.bg_light
                                                    border.width: 1
                                                    border.color: root.activeTag === modelData.name ? theme.accent : "#504945"
                                                    radius: 2

                                                    Text {
                                                        id: chipText

                                                        anchors.centerIn: parent
                                                        text: modelData.name + " " + modelData.count
                                                        color: root.activeTag === modelData.name ? theme.bg : theme.accent
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 7
                                                    }

                                                    MouseArea {
                                                        anchors.fill: parent
                                                        onClicked: {
                                                            if (root.activeTag === modelData.name)
                                                                root.activeTag = "";
                                                            else
                                                                root.activeTag = modelData.name;
                                                            root.closeEditor();
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        // Clear filter link
                                        Text {
                                            visible: root.filterText !== "" || root.activeTag !== ""
                                            text: "clear filters"
                                            color: "#928374"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 7

                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: {
                                                    root.filterText = "";
                                                    root.activeTag = "";
                                                    searchField.text = "";
                                                }
                                            }
                                        }
                                    }

                                    // Asset grid
                                    Grid {
                                        width: parent.width
                                        columns: 4
                                        spacing: 4

                                        Repeater {
                                            model: root.filteredAssets().slice(root.currentPage * 20, (root.currentPage + 1) * 20)

                                            delegate: Column {
                                                id: tileCol

                                                property var asset: modelData

                                                width: (mainLayout.width - 12) / 4
                                                spacing: 2

                                                Rectangle {
                                                    id: tileBox

                                                    width: parent.width
                                                    height: parent.width
                                                    color: theme.bg_dark
                                                    border.width: 1
                                                    border.color: (tileMouse.containsMouse || (root.focusSection === root.sectionHistoryGrid && root.focusIndex === index)) ? theme.accent : theme.bg_light
                                                    opacity: modelData.deleted ? 0.4 : 1

                                                    Image {
                                                        id: tileImage

                                                        anchors.fill: parent
                                                        anchors.margins: 1
                                                        source: modelData.deleted ? "" : ("file://" + modelData.thumbnail_path)
                                                        sourceSize.width: 120
                                                        sourceSize.height: 120
                                                        fillMode: Image.PreserveAspectCrop
                                                        asynchronous: true
                                                        cache: true
                                                        visible: status !== Image.Error && !modelData.deleted
                                                    }

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: modelData.type === "screenshot" ? "󰄀" : "󰑋"
                                                        color: modelData.type === "screenshot" ? "#8ec07c" : "#fe8019"
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 12
                                                        visible: !tileImage.visible && !modelData.deleted
                                                    }

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "󰀨"
                                                        color: "#fb4934"
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 14
                                                        visible: modelData.deleted
                                                    }

                                                    Rectangle {
                                                        visible: modelData.deleted
                                                        anchors.top: parent.top
                                                        anchors.right: parent.right
                                                        anchors.margins: 2
                                                        width: 28
                                                        height: 9
                                                        color: "#fb4934"
                                                        radius: 2

                                                        Text {
                                                            anchors.centerIn: parent
                                                            text: "deleted"
                                                            color: "#1d2021"
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 6
                                                            font.bold: true
                                                        }
                                                    }

                                                    // Tag strip on hover
                                                    Rectangle {
                                                        id: tagStrip

                                                        visible: tileMouse.containsMouse && modelData.tags.length > 0
                                                        anchors.left: parent.left
                                                        anchors.right: parent.right
                                                        anchors.bottom: parent.bottom
                                                        height: 12
                                                        color: "#1d2021"
                                                        opacity: 0.85

                                                        Flow {
                                                            anchors.fill: parent
                                                            anchors.margins: 1
                                                            spacing: 1

                                                            Repeater {
                                                                model: modelData.tags.slice(0, 3)

                                                                delegate: Rectangle {
                                                                    height: 9
                                                                    width: tstripText.implicitWidth + 6
                                                                    color: theme.accent
                                                                    radius: 1

                                                                    Text {
                                                                        id: tstripText

                                                                        anchors.centerIn: parent
                                                                        text: modelData
                                                                        color: theme.bg
                                                                        font.family: "FiraCode Nerd Font"
                                                                        font.pixelSize: 6
                                                                    }
                                                                }
                                                            }

                                                            Text {
                                                                visible: modelData.tags.length > 3
                                                                text: "+" + (modelData.tags.length - 3)
                                                                color: theme.accent
                                                                font.family: "FiraCode Nerd Font"
                                                                font.pixelSize: 6
                                                            }
                                                        }
                                                    }

                                                    MouseArea {
                                                        id: tileMouse

                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                                                        onClicked: function (mouse) {
                                                            if (mouse.button === Qt.RightButton) {
                                                                root.previewAsset = modelData;
                                                                return;
                                                            }
                                                            if (modelData.deleted)
                                                                return;

                                                            Quickshell.execDetached(["sh", "-c", "echo -n '" + modelData.source_path + "' | wl-copy && notify-send -t 1000 -a 'Media' 'Copied path to clipboard'"]);
                                                            root.closePreview();
                                                            win.closePopup();
                                                        }
                                                    }
                                                }

                                                Text {
                                                    width: parent.width
                                                    horizontalAlignment: Text.AlignHCenter
                                                    text: root.basename(modelData.source_path)
                                                    color: theme.accent
                                                    font.family: "FiraCode Nerd Font"
                                                    font.pixelSize: 7
                                                    elide: Text.ElideRight
                                                }
                                            }
                                        }
                                    }

                                    // Pagination controls
                                    Row {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        spacing: 12
                                        visible: root.filteredAssets().length > 20

                                        Text {
                                            text: "◀ Prev"
                                            color: root.currentPage > 0 ? theme.accent : "#504945"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true

                                            MouseArea {
                                                anchors.fill: parent
                                                enabled: root.currentPage > 0
                                                onClicked: {
                                                    root.currentPage--;
                                                    root.closePreview();
                                                }
                                            }
                                        }

                                        Text {
                                            text: "Page " + (root.currentPage + 1) + " of " + Math.ceil(root.filteredAssets().length / 20)
                                            color: "#928374"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                        }

                                        Text {
                                            text: "Next ▶"
                                            color: (root.currentPage + 1) * 20 < root.filteredAssets().length ? theme.accent : "#504945"
                                            font.family: "FiraCode Nerd Font"
                                            font.pixelSize: 8
                                            font.bold: true

                                            MouseArea {
                                                anchors.fill: parent
                                                enabled: (root.currentPage + 1) * 20 < root.filteredAssets().length
                                                onClicked: {
                                                    root.currentPage++;
                                                    root.closePreview();
                                                }
                                            }
                                        }
                                    }

                                    // "Showing N of M" footer
                                    Text {
                                        visible: root.filteredAssets().length > 0
                                        text: "showing " + (root.filteredAssets().length === 0 ? "0" : ((root.currentPage * 20 + 1) + "-" + Math.min((root.currentPage + 1) * 20, root.filteredAssets().length))) + " of " + root.filteredAssets().length
                                        color: "#928374"
                                        font.family: "FiraCode Nerd Font"
                                        font.pixelSize: 7
                                    }
                                }

                                // OCR History Tab
                                Column {
                                    width: parent.width
                                    spacing: 4
                                    visible: root.activeHistoryTab === "OCR"

                                    Repeater {
                                        model: root.history.filter(function (item) {
                                            return item.type === "ocr";
                                        })

                                        delegate: Column {
                                            width: parent.width
                                            spacing: 0

                                            // Collapsible Header Row
                                            Rectangle {
                                                width: parent.width
                                                height: 18
                                                color: theme.bg_dark

                                                Item {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 6
                                                    anchors.rightMargin: 6
                                                    anchors.topMargin: 2
                                                    anchors.bottomMargin: 2

                                                    Text {
                                                        id: ocrHeaderVal

                                                        anchors.left: parent.left
                                                        anchors.right: ocrArrow.left
                                                        anchors.rightMargin: 4
                                                        text: {
                                                            var clean = modelData.detail.replace(/[\r\n\t]+/g, " ").trim();
                                                            if (clean.length > 25)
                                                                return clean.substring(0, 25) + "...";

                                                            return clean;
                                                        }
                                                        color: theme.accent
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 8
                                                        elide: Text.ElideRight
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }

                                                    Text {
                                                        id: ocrArrow

                                                        text: root.expandedOcrIndex === index ? "󰅃" : "󰅀"
                                                        color: "#928374"
                                                        font.family: "FiraCode Nerd Font"
                                                        font.pixelSize: 8
                                                        anchors.right: parent.right
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                                    onClicked: function (mouse) {
                                                        if (mouse.button === Qt.RightButton) {
                                                            root.previewOcrText = modelData.detail;
                                                            return;
                                                        }
                                                        if (root.expandedOcrIndex === index)
                                                            root.expandedOcrIndex = -1;
                                                        else
                                                            root.expandedOcrIndex = index;
                                                    }
                                                }
                                            }

                                            // Expanded Text & Copy Row
                                            Rectangle {
                                                width: parent.width
                                                height: expandedLayout.childrenRect.height + 10
                                                color: theme.bg_dark
                                                visible: root.expandedOcrIndex === index

                                                Column {
                                                    id: expandedLayout

                                                    anchors.top: parent.top
                                                    anchors.left: parent.left
                                                    anchors.right: parent.right
                                                    anchors.margins: 4
                                                    spacing: 4

                                                    // Subtle separator
                                                    Rectangle {
                                                        width: parent.width
                                                        height: 1
                                                        color: "#504945"
                                                    }

                                                    Flickable {
                                                        id: ocrFlick

                                                        anchors.left: parent.left
                                                        anchors.right: parent.right
                                                        height: Math.min(ocrContentText.implicitHeight, 80)
                                                        contentHeight: ocrContentText.implicitHeight
                                                        clip: true
                                                        flickableDirection: Flickable.VerticalFlick
                                                        boundsBehavior: Flickable.StopAtBounds

                                                        Text {
                                                            id: ocrContentText

                                                            width: ocrFlick.width
                                                            text: modelData.detail
                                                            color: theme.accent
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 8
                                                            wrapMode: Text.Wrap
                                                        }

                                                        ScrollBar.vertical: ScrollBar {
                                                            policy: ocrFlick.contentHeight > ocrFlick.height ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                                                            width: 3

                                                            contentItem: Rectangle {
                                                                radius: 2
                                                                color: "#928374"
                                                                opacity: 0.6
                                                            }
                                                        }
                                                    }

                                                    // Copy Action Button
                                                    Rectangle {
                                                        width: 68
                                                        height: 14
                                                        color: theme.bg_light
                                                        border.width: 1
                                                        border.color: "#504945"
                                                        anchors.right: parent.right

                                                        Text {
                                                            anchors.centerIn: parent
                                                            text: "󰆏 Copy Text"
                                                            color: theme.accent
                                                            font.family: "FiraCode Nerd Font"
                                                            font.pixelSize: 7
                                                        }

                                                        MouseArea {
                                                            anchors.fill: parent
                                                            hoverEnabled: true
                                                            onEntered: parent.border.color = theme.accent
                                                            onExited: parent.border.color = "#504945"
                                                            onClicked: {
                                                                Quickshell.execDetached(["sh", "-c", "echo -n '" + modelData.detail.replace(/'/g, "'\\''") + "' | wl-copy && notify-send -t 1000 -a 'OCR' 'Copied OCR text'"]);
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
                    }
                }

                Loader {
                    id: previewLoader

                    active: root.previewAsset !== null || root.previewOcrText !== ""
                    source: "preview_window.qml"
                    onLoaded: {
                        item.rootObj = root;
                        item.winObj = win;
                        item.themeObj = theme;
                    }
                }
            }
        }
    }
}
