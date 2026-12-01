//@ pragma UseQApplication
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Notifications
import Quickshell.Wayland

import "Store.js" as Store
import "Security.js" as Security
import "Layout.js" as Layout
import "Markup.js" as Markup
import "Delivery.js" as Delivery

Scope {
    id: service

    readonly property string homeDir: Quickshell.env("HOME")
    readonly property string stateDir: homeDir + "/.local/state/doty/notifications"
    readonly property string livePath: stateDir + "/live.json"
    readonly property string historyPath: stateDir + "/history.json"
    readonly property string quietPath: stateDir + "/quiet.json"
    readonly property string soundPath: homeDir + "/.config/quickshell/notifications/noti.mp3"
    property double lastSoundAt: 0

    function playNotificationSound(hints) {
        if (hints && (hints["suppress-sound"] === true || hints["suppress-sound"] === 1))
            return;
        var nowMs = Date.now();
        if (nowMs - service.lastSoundAt < 180)
            return;
        service.lastSoundAt = nowMs;
        Quickshell.execDetached(["pw-play", service.soundPath]);
    }

    Theme {
        id: theme
    }

    // QObject refs map keyed by internal slot key (never stored in ListModel roles)
    property var refs: ({})
    property int keySeq: 1
    property int nextFallbackId: 100000
    property bool shuttingDown: false

    // Quiet / Do Not Disturb
    property bool doNotDisturb: false

    // Deck / Display state
    property string deckDisplayName: ""
    readonly property var displayNames: Quickshell.screens.map(function (s) { return s.name; })
    readonly property string focusedDisplayName: {
        var name = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : "";
        return displayNames.indexOf(name) >= 0 ? name : (displayNames[0] || "");
    }
    readonly property string targetDisplayName: displayNames.indexOf(deckDisplayName) >= 0 ? deckDisplayName : focusedDisplayName

    onDisplayNamesChanged: {
        if (deckDisplayName && displayNames.indexOf(deckDisplayName) < 0)
            deckDisplayName = focusedDisplayName;
    }

    function pinDeckDisplay() {
        if (toasts.count === 0)
            deckDisplayName = focusedDisplayName;
    }

    function showsOn(name) {
        return name === targetDisplayName;
    }

    // Durations
    readonly property int lowDuration: 4500
    readonly property int normalDuration: 7000
    readonly property int maxDuration: 30000

    function durationFor(row) {
        if (!row)
            return normalDuration;
        if (Number(row.urgency) === 2 || row.sticky)
            return 0;
        var base = Number(row.urgency) === 0 ? lowDuration : normalDuration;
        var exp = Number(row.expireTimeout || 0);
        if (exp > 0)
            return Math.min(maxDuration, Math.max(1200, exp));
        return base;
    }

    // Models
    ListModel {
        id: toasts
    }

    property var historyList: []

    // UI interaction state
    property bool expanded: false
    property string openDeck: ""
    property string hoverKey: ""
    property bool keyboardMode: false
    property string keyboardKey: ""
    property bool jumping: false
    property double nowTick: Date.now()

    Timer {
        interval: 20000
        repeat: true
        running: toasts.count > 0
        onTriggered: service.nowTick = Date.now()
    }

    // Hyprland fullscreen detection (direct scanout + quiet mode under fullscreen)
    property int hyprRevision: 0

    function fullscreenOn(name) {
        var _rev = hyprRevision;
        if (!name)
            return false;
        var screen = null;
        for (var s = 0; s < Quickshell.screens.length; s++) {
            if (String(Quickshell.screens[s].name) === name)
                screen = Quickshell.screens[s];
        }
        var monitor = screen ? Hyprland.monitorFor(screen) : null;
        if (!monitor)
            return false;
        var special = monitor.lastIpcObject ? monitor.lastIpcObject.specialWorkspace : null;
        var specialName = special && special.name ? String(special.name) : "";
        if (specialName) {
            var all = Hyprland.toplevels ? Hyprland.toplevels.values : [];
            for (var t = 0; t < all.length; t++) {
                var tl = all[t];
                if (!tl || !tl.workspace || tl.workspace.name !== specialName)
                    continue;
                var topIpc = tl.lastIpcObject || {};
                if ((Number(topIpc.fullscreen) & 2) !== 0)
                    return true;
            }
            return false;
        }
        var ws = monitor.activeWorkspace;
        if (!ws || !ws.hasFullscreen)
            return false;
        var wins = ws.toplevels ? ws.toplevels.values : [];
        for (var i = 0; i < wins.length; i++) {
            var ipc = wins[i].lastIpcObject || {};
            if ((Number(ipc.fullscreen) & 2) !== 0)
                return true;
        }
        return false;
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            switch (event.name) {
            case "fullscreen":
            case "openwindow":
            case "closewindow":
            case "movewindowv2":
            case "activewindowv2":
            case "workspacev2":
            case "focusedmonv2":
            case "changefloatingmode":
            case "activespecial":
            case "activespecialv2":
                hyprRefresh.restart();
            }
        }
    }

    Timer {
        id: hyprRefresh
        interval: 100
        onTriggered: {
            Hyprland.refreshMonitors();
            Hyprland.refreshWorkspaces();
            Hyprland.refreshToplevels();
            hyprSettle.restart();
        }
    }

    Timer {
        id: hyprSettle
        interval: 220
        onTriggered: service.hyprRevision++
    }

    // Persistence
    property bool dirReady: false
    property bool pendingSaveLive: false
    property bool pendingSaveHistory: false
    property bool pendingSaveQuiet: false
    property bool stateLoaded: false

    Process {
        id: mkdirProc
        command: ["mkdir", "-p", service.stateDir]
        running: true
        onExited: (code, status) => {
            service.dirReady = (code === 0);
            quietFile.reload();
            historyFile.reload();
            liveFile.reload();
        }
    }

    FileView {
        id: quietFile
        path: "file://" + service.quietPath
        onLoaded: {
            try {
                var txt = quietFile.text().trim();
                if (txt) {
                    var parsed = JSON.parse(txt);
                    service.doNotDisturb = parsed.dnd === true;
                }
            } catch (e) {}
        }
    }

    FileView {
        id: historyFile
        path: "file://" + service.historyPath
        onLoaded: {
            try {
                var txt = historyFile.text().trim();
                if (txt) {
                    var arr = JSON.parse(txt);
                    if (Array.isArray(arr)) {
                        var nowSec = Date.now() / 1000;
                        service.historyList = arr.filter(function (entry) {
                            return entry && entry.summary !== undefined && (!entry.closed_ts || (nowSec - Number(entry.closed_ts)) < Store.HISTORY_TTL);
                        }).slice(0, Store.MAX_HISTORY);
                    }
                }
            } catch (e) {}
        }
    }

    FileView {
        id: liveFile
        path: "file://" + service.livePath
        onLoaded: {
            if (service.stateLoaded)
                return;
            service.stateLoaded = true;
            try {
                var txt = liveFile.text().trim();
                if (txt) {
                    var arr = JSON.parse(txt);
                    if (Array.isArray(arr))
                        restoreRows(arr, false);
                }
            } catch (e) {}
        }
        onLoadFailed: err => {
            service.stateLoaded = true;
        }
    }

    Timer {
        id: saveDebounce
        interval: 120
        repeat: false
        onTriggered: service.flushSaves()
    }

    function saveSoon(kind) {
        if (kind === "live")
            pendingSaveLive = true;
        else if (kind === "history")
            pendingSaveHistory = true;
        else if (kind === "quiet")
            pendingSaveQuiet = true;
        saveDebounce.restart();
    }

    function writeJsonFile(filePath, jsonText) {
        Quickshell.execDetached([
            "sh", "-c",
            "mkdir -p \"$1\" && tmp=\"$2.tmp.$$\" && printf '%s' \"$3\" > \"$tmp\" && mv -f \"$tmp\" \"$2\"",
            "sh", service.stateDir, filePath, jsonText
        ]);
    }

    function flushSaves() {
        if (!dirReady)
            return;
        if (pendingSaveLive) {
            pendingSaveLive = false;
            var out = [];
            for (var i = 0; i < toasts.count; i++) {
                var row = toasts.get(i);
                if (row.transient)
                    continue;
                var item = Store.persistable(row);
                if (item)
                    out.push(item);
            }
            writeJsonFile(service.livePath, JSON.stringify(out));
        }
        if (pendingSaveHistory) {
            pendingSaveHistory = false;
            writeJsonFile(service.historyPath, JSON.stringify(service.historyList.slice(0, Store.MAX_HISTORY)));
        }
        if (pendingSaveQuiet) {
            pendingSaveQuiet = false;
            writeJsonFile(service.quietPath, JSON.stringify({ dnd: service.doNotDisturb }));
        }
    }

    function setDoNotDisturb(value) {
        var on = !!value;
        if (on === doNotDisturb)
            return;
        doNotDisturb = on;
        saveSoon("quiet");
    }

    // Core Toast Lifecycle
    function nextKey() {
        return "n" + Date.now() + "_" + (keySeq++);
    }

    function indexForKey(key) {
        for (var i = 0; i < toasts.count; i++) {
            if (toasts.get(i).key === key)
                return i;
        }
        return -1;
    }

    function indexForOriginalId(idVal) {
        var target = Number(idVal);
        if (!target)
            return -1;
        for (var i = 0; i < toasts.count; i++) {
            if (Number(toasts.get(i).originalId) === target)
                return i;
        }
        return -1;
    }

    function keyByNotification(n) {
        for (var k in refs) {
            if (refs[k] === n)
                return k;
        }
        return "";
    }

    function addToHistory(row, reason) {
        if (!row || row.transient)
            return;
        var entry = Store.persistable(row);
        if (!entry)
            return;
        entry.closed_ts = Date.now() / 1000;
        entry.closed_reason = reason || "dismissed";

        var filtered = [];
        for (var i = 0; i < historyList.length; i++) {
            if (historyList[i].key !== entry.key)
                filtered.push(historyList[i]);
        }
        filtered.unshift(entry);
        historyList = filtered.slice(0, Store.MAX_HISTORY);
        saveSoon("history");
    }

    function closeToast(key, reason, dismissRemote) {
        var idx = indexForKey(key);
        if (idx < 0)
            return false;
        var row = toasts.get(idx);
        var copy = {};
        for (var k in Store.SHAPE)
            copy[k] = row[k];

        toasts.remove(idx);
        var n = refs[key];
        if (n) {
            delete refs[key];
            if (dismissRemote !== false) {
                try {
                    n.dismiss();
                } catch (e) {}
            }
        }

        if (reason !== "replaced")
            addToHistory(copy, reason || "dismissed");

        if (keyboardKey === key) {
            if (toasts.count > 0)
                keyboardKey = String(toasts.get(Math.min(idx, toasts.count - 1)).key);
            else
                stopKeyboard();
        }
        if (toasts.count === 0) {
            expanded = false;
            openDeck = "";
            hoverKey = "";
            deckDisplayName = "";
        }
        saveSoon("live");
        return true;
    }

    property bool clearingAll: false
    property string clearAllReason: "dismissed"

    Timer {
        id: clearAllTimer
        repeat: false
        onTriggered: service.finishClearAll()
    }

    function finishClearAll() {
        clearAllTimer.stop();
        service.clearingAll = false;
        var keys = [];
        for (var i = 0; i < toasts.count; i++)
            keys.push(String(toasts.get(i).key));
        for (var j = 0; j < keys.length; j++)
            closeToast(keys[j], service.clearAllReason || "dismissed", true);
    }

    function clearAll(reason, immediate) {
        if (toasts.count === 0)
            return;
        service.clearAllReason = reason || "dismissed";
        if (immediate) {
            finishClearAll();
            return;
        }
        if (service.clearingAll)
            return;
        service.clearingAll = true;
        clearAllTimer.interval = 180 + Math.min(4, Math.max(0, toasts.count - 1)) * 35;
        clearAllTimer.restart();
    }

    function enforceMaxLive() {
        while (toasts.count >= Store.MAX_LIVE) {
            var oldest = toasts.get(toasts.count - 1);
            closeToast(String(oldest.key), "overflow", true);
        }
    }

    function findDuplicateKey(row) {
        for (var i = 0; i < toasts.count; i++) {
            var cur = toasts.get(i);
            if (Store.isDuplicate(row, cur))
                return String(cur.key);
        }
        return "";
    }

    function showRow(row) {
        pinDeckDisplay();
        enforceMaxLive();
        toasts.insert(0, row);
        saveSoon("live");
    }

    function restoreRows(entries, isReplay) {
        if (!Array.isArray(entries))
            return;
        for (var i = entries.length - 1; i >= 0; i--) {
            var row = Store.restored(entries[i]);
            if (!row)
                continue;
            if (!row.originalId)
                row.originalId = service.nextFallbackId++;
            if (indexForKey(row.key) >= 0) {
                if (!isReplay)
                    continue;
                row.key = nextKey();
                row.groupKey = Markup.regroup(row);
            }
            showRow(row);
        }
    }

    function replayHistory() {
        var items = historyList.slice(0, 6);
        if (items.length === 0) {
            var key = nextKey();
            var row = Store.normalise({
                key: key,
                originalId: service.nextFallbackId++,
                app: "doty-notify",
                summary: "No recent notifications",
                glyph: "󰂜",
                urgency: 0,
                transient: true,
                ts: Date.now() / 1000
            });
            row.duration = lowDuration;
            row.restored = true;
            showRow(row);
        } else {
            restoreRows(items, true);
        }
    }

    function restoreLastFromHistory() {
        if (historyList.length === 0)
            return false;
        var copy = historyList.slice();
        var latest = copy.shift();
        historyList = copy;
        saveSoon("history");
        restoreRows([latest], true);
        return true;
    }

    property var queuedUpdates: ({})
    Timer {
        id: coalesceTimer
        interval: 0
        repeat: false
        onTriggered: {
            var pending = service.queuedUpdates;
            service.queuedUpdates = ({});
            for (var key in pending) {
                var n = service.refs[key];
                var idx = service.indexForKey(key);
                if (!n || idx < 0)
                    continue;
                var row = Store.snapshot(n, key, NotificationUrgency);
                row.duration = service.durationFor(row);
                Store.applyTo(toasts, idx, row);
            }
            service.saveSoon("live");
        }
    }

    function queueUpdate(key) {
        queuedUpdates[key] = true;
        coalesceTimer.restart();
    }

    function watchNotification(n, key) {
        function bump() {
            service.queueUpdate(key);
        }
        n.summaryChanged.connect(bump);
        n.bodyChanged.connect(bump);
        n.appNameChanged.connect(bump);
        n.appIconChanged.connect(bump);
        n.imageChanged.connect(bump);
        n.urgencyChanged.connect(bump);
        n.expireTimeoutChanged.connect(bump);
        n.actionsChanged.connect(bump);
        n.hintsChanged.connect(bump);
        n.closed.connect(function (reason) {
            if (service.shuttingDown)
                return;
            var reasonStr = "closed";
            if (reason === NotificationCloseReason.Expired)
                reasonStr = "expired";
            else if (reason === NotificationCloseReason.DismissedByUser)
                reasonStr = "dismissed";
            service.closeToast(key, reasonStr, false);
        });
    }

    function handleNotification(n) {
        if (!n)
            return;
        if (service.clearingAll)
            finishClearAll();
        var existingKey = keyByNotification(n);
        if (existingKey) {
            queueUpdate(existingKey);
            return;
        }

        // Also match replaces_id if a distinct QObject carries the same id
        if (Number(n.id) > 0) {
            var sameIdIdx = indexForOriginalId(n.id);
            if (sameIdIdx >= 0) {
                var oldKey = String(toasts.get(sameIdIdx).key);
                var oldRef = refs[oldKey];
                if (oldRef && oldRef !== n) {
                    n.tracked = true;
                    refs[oldKey] = n;
                    watchNotification(n, oldKey);
                }
                var updated = Store.snapshot(n, oldKey, NotificationUrgency);
                updated.duration = durationFor(updated);
                Store.applyTo(toasts, sameIdIdx, updated);
                saveSoon("live");
                return;
            }
        }

        var key = nextKey();
        var row = Store.snapshot(n, key, NotificationUrgency);
        if (!row.originalId)
            row.originalId = service.nextFallbackId++;
        row.duration = durationFor(row);

        var dupKey = findDuplicateKey(row);
        if (dupKey) {
            var dupIdx = indexForKey(dupKey);
            var oldDupRef = refs[dupKey];
            n.tracked = true;
            refs[dupKey] = n;
            watchNotification(n, dupKey);
            row.key = dupKey;
            Store.applyTo(toasts, dupIdx, row);
            if (oldDupRef && oldDupRef !== n) {
                try { oldDupRef.close(); } catch (e) {}
            }
            saveSoon("live");
            return;
        }

        var quiet = Delivery.quietReason(row, doNotDisturb, fullscreenOn(targetDisplayName));
        if (quiet !== "") {
            if (!Delivery.isEphemeral(row))
                addToHistory(row, quiet);
            try { n.dismiss(); } catch (e) {}
            return;
        }

        n.tracked = true;
        refs[key] = n;
        watchNotification(n, key);
        showRow(row);
        playNotificationSound(n.hints);
    }

    // Activation & Action Execution
    function focusAppOrWindow(row) {
        var tls = Hyprland.toplevels ? Hyprland.toplevels.values : [];
        var pid = Number(row.senderPid || 0);
        if (pid > 0) {
            for (var i = 0; i < tls.length; i++) {
                var ipc = tls[i].lastIpcObject || {};
                if (Number(ipc.pid) === pid && ipc.address) {
                    Hyprland.dispatch("focuswindow address:" + ipc.address);
                    return true;
                }
            }
        }
        var candidates = [
            String(row.appIcon || "").toLowerCase(),
            String(row.app || "").toLowerCase(),
            String(row.source || "").toLowerCase()
        ];
        for (var c = 0; c < candidates.length; c++) {
            var needle = candidates[c];
            if (!needle)
                continue;
            for (var j = 0; j < tls.length; j++) {
                var tIpc = tls[j].lastIpcObject || {};
                var cls = String(tIpc.class || "").toLowerCase();
                var title = String(tIpc.title || "").toLowerCase();
                if ((cls && (cls === needle || cls.indexOf(needle) >= 0)) || (title && title.indexOf(needle) >= 0)) {
                    if (tIpc.address) {
                        Hyprland.dispatch("focuswindow address:" + tIpc.address);
                        return true;
                    }
                }
            }
        }
        return false;
    }

    function activateToast(key) {
        var idx = indexForKey(key);
        if (idx < 0)
            return false;
        var row = toasts.get(idx);
        var argv = Security.parseExecArgv(row.execArgv);
        if (argv) {
            Quickshell.execDetached(argv);
            closeToast(key, "activated", true);
            return true;
        }
        var n = refs[key];
        if (n && n.actions) {
            for (var i = 0; i < n.actions.length; i++) {
                if (n.actions[i] && n.actions[i].identifier === "default") {
                    n.actions[i].invoke();
                    closeToast(key, "activated", true);
                    return true;
                }
            }
        }
        if (focusAppOrWindow(row)) {
            closeToast(key, "activated", true);
            return true;
        }
        if (row.link) {
            Security.openExternalUrl(row.link);
            closeToast(key, "activated", true);
            return true;
        }
        closeToast(key, "activated", true);
        return true;
    }

    function invokeAction(key, identifier) {
        var n = refs[key];
        if (n && n.actions) {
            for (var i = 0; i < n.actions.length; i++) {
                if (n.actions[i] && String(n.actions[i].identifier) === String(identifier)) {
                    n.actions[i].invoke();
                    closeToast(key, "action", true);
                    return true;
                }
            }
        }
        return false;
    }

    function invokeExec(key, index) {
        var idx = indexForKey(key);
        if (idx < 0)
            return false;
        var row = toasts.get(idx);
        var list = Security.parseExecActions(row.execActions) || [];
        if (index >= 0 && index < list.length) {
            Quickshell.execDetached(list[index].argv);
            closeToast(key, "action", true);
            return true;
        }
        return false;
    }

    function sendReply(key, text) {
        var n = refs[key];
        if (!n)
            return false;
        try {
            n.sendInlineReply(text);
            closeToast(key, "replied", true);
            return true;
        } catch (e) {
            return false;
        }
    }

    // Keyboard mode
    Timer {
        id: kbTimeout
        interval: 10000
        repeat: false
        onTriggered: service.stopKeyboard()
    }

    function startKeyboard() {
        if (toasts.count === 0)
            return false;
        keyboardMode = true;
        expanded = true;
        openDeck = "";
        keyboardKey = String(toasts.get(0).key);
        kbTimeout.restart();
        return true;
    }

    function stopKeyboard() {
        kbTimeout.stop();
        keyboardMode = false;
        keyboardKey = "";
        if (!hoverKey)
            expanded = false;
    }

    function moveKeyboard(dir) {
        if (toasts.count === 0) {
            stopKeyboard();
            return;
        }
        kbTimeout.restart();
        var cur = indexForKey(keyboardKey);
        if (cur < 0)
            cur = 0;
        var next = (cur + dir + toasts.count) % toasts.count;
        keyboardKey = String(toasts.get(next).key);
    }

    // Server
    NotificationServer {
        id: server
        keepOnReload: false
        imageSupported: true
        actionsSupported: true
        bodyMarkupSupported: true
        bodyHyperlinksSupported: true
        persistenceSupported: true
        inlineReplySupported: true

        onNotification: notification => service.handleNotification(notification)
    }

    // IPC API for keybinds, bar, notif_popup, and doty-notify-ctl
    IpcHandler {
        target: "notifications"

        function ping(): string {
            return "ok";
        }

        function isDnd(): string {
            return service.doNotDisturb ? "on" : "off";
        }

        function toggleDnd(): string {
            service.setDoNotDisturb(!service.doNotDisturb);
            return isDnd();
        }

        function setDnd(value: string): string {
            var v = String(value || "").toLowerCase();
            service.setDoNotDisturb(v === "true" || v === "1" || v === "on" || v === "yes");
            return isDnd();
        }

        function dismissOne(): string {
            if (toasts.count === 0)
                return "none";
            return service.closeToast(String(toasts.get(0).key), "dismissed", true) ? "ok" : "none";
        }

        function dismissId(idStr: string): string {
            var idx = service.indexForKey(idStr);
            if (idx < 0)
                idx = service.indexForOriginalId(idStr);
            if (idx < 0)
                return "none";
            return service.closeToast(String(toasts.get(idx).key), "dismissed", true) ? "ok" : "none";
        }

        function dismiss(summary: string): string {
            var needle = String(summary || "");
            if (!needle)
                return "none";
            var keys = [];
            for (var i = 0; i < toasts.count; i++) {
                if (String(toasts.get(i).summary || "").indexOf(needle) !== -1)
                    keys.push(String(toasts.get(i).key));
            }
            for (var j = 0; j < keys.length; j++)
                service.closeToast(keys[j], "dismissed", true);
            return keys.length > 0 ? "ok" : "none";
        }

        function dismissAll(): string {
            service.clearAll("dismissed");
            return "ok";
        }

        function restoreLast(): string {
            return service.restoreLastFromHistory() ? "ok" : "none";
        }

        function showHistory(): string {
            service.replayHistory();
            return "ok";
        }

        function clearHistory(): string {
            service.historyList = [];
            service.saveSoon("history");
            return "ok";
        }

        function invokeLast(): string {
            if (toasts.count === 0)
                return "none";
            return service.activateToast(String(toasts.get(0).key)) ? "ok" : "none";
        }

        function openById(idStr: string): string {
            var idx = service.indexForKey(idStr);
            if (idx < 0)
                idx = service.indexForOriginalId(idStr);
            if (idx < 0)
                return "none";
            return service.activateToast(String(toasts.get(idx).key)) ? "ok" : "none";
        }

        function invokeAction(n: int): string {
            if (toasts.count === 0)
                return "none";
            var row = toasts.get(0);
            var key = String(row.key);
            var acts = [];
            try { acts = JSON.parse(String(row.actionsJson || "[]")); } catch (e) {}
            var list = Delivery.deeds(row, acts);
            var idx = n - 1;
            if (idx < 0 || idx >= list.length)
                return "none";
            var deed = list[idx];
            if (deed.kind === "code") {
                Quickshell.execDetached(["wl-copy", String(deed.value)]);
                return "ok";
            }
            if (deed.kind === "exec")
                return service.invokeExec(key, Number(deed.value)) ? "ok" : "none";
            if (deed.kind === "action")
                return service.invokeAction(key, String(deed.value)) ? "ok" : "none";
            return "none";
        }

        function invokeById(idStr: string, kindOrId: string): string {
            var idx = service.indexForKey(idStr);
            if (idx < 0)
                idx = service.indexForOriginalId(idStr);
            if (idx < 0)
                return "none";
            var row = toasts.get(idx);
            var key = String(row.key);
            if (kindOrId.indexOf("exec:") === 0)
                return service.invokeExec(key, Number(kindOrId.slice(5))) ? "ok" : "none";
            if (kindOrId.indexOf("code:") === 0) {
                Quickshell.execDetached(["wl-copy", kindOrId.slice(5)]);
                return "ok";
            }
            return service.invokeAction(key, kindOrId) ? "ok" : "none";
        }

        function keyboard(): string {
            if (service.keyboardMode) {
                service.stopKeyboard();
                return "off";
            }
            return service.startKeyboard() ? "on" : "none";
        }

        function expand(): string {
            service.expanded = !service.expanded;
            if (!service.expanded)
                service.openDeck = "";
            return service.expanded ? "expanded" : "collapsed";
        }

        function count(): string {
            return String(toasts.count);
        }

        function listActive(): string {
            var out = [];
            for (var i = 0; i < toasts.count; i++) {
                var item = Store.persistable(toasts.get(i));
                if (item)
                    out.push(item);
            }
            return JSON.stringify(out);
        }

        function listHistory(): string {
            return JSON.stringify(service.historyList);
        }

        function probe(): string {
            return JSON.stringify({
                toasts: toasts.count,
                history: service.historyList.length,
                doNotDisturb: service.doNotDisturb,
                expanded: service.expanded,
                keyboardMode: service.keyboardMode,
                displays: service.displayNames,
                focusedDisplay: service.focusedDisplayName,
                targetDisplay: service.targetDisplayName
            });
        }
    }

    // Hover grace so crossing between cards does not collapse prematurely
    Timer {
        id: collapseTimer
        interval: 140
        repeat: false
        onTriggered: {
            if (!service.keyboardMode) {
                service.expanded = false;
                service.openDeck = "";
                service.hoverKey = "";
            }
        }
    }

    // Per-monitor layer surfaces
    Variants {
        model: Quickshell.screens

        delegate: PanelWindow {
            id: surface

            required property var modelData
            readonly property string screenName: modelData ? String(modelData.name) : ""
            readonly property bool showsHere: service.showsOn(screenName)
            readonly property bool stepAside: service.fullscreenOn(screenName)
            readonly property bool showingNotifications: showsHere && toasts.count > 0

            // Compute pure layout placements from current live rows & card sizes
            property var cardHeights: ({})
            property var cardWidths: ({})
            property int layoutRevision: 0

            readonly property var layoutData: {
                var _rev = surface.layoutRevision;
                var rows = [];
                for (var i = 0; i < toasts.count; i++)
                    rows.push(toasts.get(i));
                return Layout.compute(rows, {
                    expanded: service.expanded || service.keyboardMode,
                    openDeck: service.keyboardMode ? undefined : (service.openDeck || undefined),
                    gap: 6,
                    deckGap: 10,
                    heightOf: function (k) { return surface.cardHeights[k] || 56; },
                    widthOf: function (k) { return surface.cardWidths[k] || 280; }
                });
            }

            readonly property real headerHeight: (showingNotifications && (toasts.count > 1 || service.expanded || service.keyboardMode)) ? 22 : 0
            readonly property real deckWidth: Math.max(220, layoutData.width || 280)
            readonly property real deckHeight: layoutData.height + headerHeight + (headerHeight > 0 ? 6 : 0)

            screen: modelData
            visible: !stepAside || showingNotifications
            color: "transparent"
            exclusionMode: PanelWindow.ExclusionMode.Ignore
            focusable: service.keyboardMode || (showingNotifications && hasInlineReplyVisible)
            WlrLayershell.namespace: "notifications"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: service.keyboardMode
                ? WlrKeyboardFocus.Exclusive
                : (focusable && deckHover.hovered ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None)

            readonly property bool hasInlineReplyVisible: {
                for (var i = 0; i < toasts.count; i++) {
                    if (toasts.get(i).hasInlineReply)
                        return true;
                }
                return false;
            }

            anchors {
                top: true
                right: theme.floatingMode
                left: !theme.floatingMode
            }

            margins {
                top: theme.floatingMode ? 26 : 8
                right: theme.floatingMode ? 8 : 0
                left: theme.floatingMode ? 0 : 30
            }

            implicitWidth: Math.ceil(deckWidth)
            implicitHeight: Math.max(1, Math.ceil(deckHeight))

            mask: Region {
                item: showingNotifications ? deckContainer : null
            }

            Item {
                id: deckContainer
                anchors.top: parent.top
                x: theme.floatingMode ? (parent.width - width) : 0
                width: surface.deckWidth
                height: surface.deckHeight
                visible: surface.showingNotifications
                focus: service.keyboardMode

                Keys.onPressed: event => {
                    if (!service.keyboardMode)
                        return;
                    if (event.key === Qt.Key_Escape) {
                        service.stopKeyboard();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Down || event.key === Qt.Key_J || event.key === Qt.Key_Tab) {
                        service.moveKeyboard(1);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Up || event.key === Qt.Key_K || event.key === Qt.Key_Backtab) {
                        service.moveKeyboard(-1);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        service.activateToast(service.keyboardKey);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) {
                        service.closeToast(service.keyboardKey, "dismissed", true);
                        event.accepted = true;
                    } else if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
                        var nIdx = event.key - Qt.Key_1;
                        for (var i = 0; i < cardRepeater.count; i++) {
                            var item = cardRepeater.itemAt(i);
                            if (item && String(item.row.key) === service.keyboardKey) {
                                item.triggerKeyboardDeed(nIdx);
                                break;
                            }
                        }
                        event.accepted = true;
                    }
                }

                HoverHandler {
                    id: deckHover
                    onHoveredChanged: {
                        if (hovered) {
                            collapseTimer.stop();
                            service.expanded = true;
                        } else {
                            collapseTimer.restart();
                        }
                    }
                }

                // Compact header: solid accent label on left + right-aligned icon buttons
                Item {
                    id: deckToolbar
                    visible: surface.headerHeight > 0
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: 22
                    opacity: service.clearingAll ? 0 : 1

                    Behavior on opacity {
                        NumberAnimation {
                            duration: 150
                            easing.type: Easing.InOutCubic
                        }
                    }

                    Rectangle {
                        id: deckHeaderLabelBox
                        anchors.left: parent.left
                        anchors.right: toolbarIcons.left
                        anchors.rightMargin: 4
                        anchors.verticalCenter: toolbarIcons.verticalCenter
                        height: 20
                        color: theme.accent
                        radius: 0

                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: 7
                            anchors.right: dndHeaderBadge.visible ? dndHeaderBadge.left : parent.right
                            anchors.rightMargin: 6
                            anchors.verticalCenter: parent.verticalCenter
                            text: "NOTIFICATIONS (" + toasts.count + ")"
                            elide: Text.ElideRight
                            color: theme.bg
                            font.family: "FiraCode Nerd Font"
                            font.pixelSize: 8
                            font.bold: true
                            renderType: Text.NativeRendering
                        }

                        Text {
                            id: dndHeaderBadge
                            visible: service.doNotDisturb
                            anchors.right: parent.right
                            anchors.rightMargin: 7
                            anchors.verticalCenter: parent.verticalCenter
                            text: "DND"
                            color: theme.bg
                            font.family: "FiraCode Nerd Font"
                            font.pixelSize: 8
                            font.bold: true
                            renderType: Text.NativeRendering
                        }
                    }

                    Row {
                        id: toolbarIcons
                        anchors.top: parent.top
                        anchors.right: parent.right
                        spacing: 4

                        Rectangle {
                            height: 20
                            width: 20
                            color: service.doNotDisturb || dndMouse.containsMouse
                                ? theme.accent
                                : (theme.glassEnabled ? Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0.85) : theme.bg)
                            border.width: 1
                            border.color: theme.accent
                            radius: 0

                            Text {
                                id: dndLbl
                                anchors.centerIn: parent
                                text: service.doNotDisturb ? "󰂛" : "󰂚"
                                color: (service.doNotDisturb || dndMouse.containsMouse) ? theme.bg : theme.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 11
                                renderType: Text.NativeRendering
                            }

                            MouseArea {
                                id: dndMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: service.setDoNotDisturb(!service.doNotDisturb)
                            }
                        }

                        Rectangle {
                            height: 20
                            width: 20
                            color: clearMouse.containsMouse
                                ? theme.accent
                                : (theme.glassEnabled ? Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0.85) : theme.bg)
                            border.width: 1
                            border.color: theme.accent
                            radius: 0

                            Text {
                                id: clearLbl
                                anchors.centerIn: parent
                                text: "󰎟"
                                color: clearMouse.containsMouse ? theme.bg : theme.accent
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 11
                                renderType: Text.NativeRendering
                            }

                            MouseArea {
                                id: clearMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: service.clearAll("dismissed")
                            }
                        }
                    }
                }

                Item {
                    id: cardsArea
                    anchors {
                        top: deckToolbar.visible ? deckToolbar.bottom : parent.top
                        topMargin: deckToolbar.visible ? 6 : 0
                        left: parent.left
                        right: parent.right
                        bottom: parent.bottom
                    }

                    Repeater {
                        id: cardRepeater
                        model: surface.showsHere ? toasts : null

                        delegate: Toast {
                            id: toastItem
                            required property var modelData
                            required property int index
                            readonly property string itemKey: String(modelData.key || "")

                            themeObj: theme
                            row: modelData
                            scene: service
                            place: surface.layoutData.placements[itemKey] || ({ y: 0, scale: 1, opacity: 1, z: 1, front: true, hidden: false })
                            actions: {
                                var refObj = service.refs[itemKey];
                                if (refObj && refObj.actions) {
                                    var out = [];
                                    for (var i = 0; i < refObj.actions.length; i++) {
                                        var a = refObj.actions[i];
                                        if (a && a.identifier !== "default" && a.identifier !== "settings")
                                            out.push({ id: a.identifier, text: a.text });
                                    }
                                    return out;
                                }
                                return [];
                            }
                            expanded: service.expanded || service.keyboardMode
                            sole: toasts.count === 1
                            paused: deckHover.hovered || hovered || service.expanded || service.keyboardMode
                            selected: service.keyboardMode && service.keyboardKey === itemKey
                            leaving: service.clearingAll
                            exitDelayMs: Math.max(0, Math.min(4, index)) * 35
                            now: service.nowTick

                            x: theme.floatingMode ? (parent.width - width) : 0

                            function reportGeometry() {
                                var h = Math.ceil(toastItem.contentHeight);
                                var w = Math.ceil(toastItem.naturalWidth);
                                if (surface.cardHeights[itemKey] !== h || surface.cardWidths[itemKey] !== w) {
                                    var ch = Object.assign({}, surface.cardHeights);
                                    var cw = Object.assign({}, surface.cardWidths);
                                    ch[itemKey] = h;
                                    cw[itemKey] = w;
                                    surface.cardHeights = ch;
                                    surface.cardWidths = cw;
                                    surface.layoutRevision++;
                                }
                            }

                            Component.onCompleted: reportGeometry()
                            onContentHeightChanged: reportGeometry()
                            onNaturalWidthChanged: reportGeometry()

                            onExpired: service.closeToast(itemKey, "expired", true)
                            onActivated: service.activateToast(itemKey)
                            onDismissed: service.closeToast(itemKey, "dismissed", true)
                            onActionInvoked: identifier => service.invokeAction(itemKey, identifier)
                            onExecInvoked: execIdx => service.invokeExec(itemKey, execIdx)
                            onInlineReplySent: text => service.sendReply(itemKey, text)
                        }
                    }
                }
            }
        }
    }
}
