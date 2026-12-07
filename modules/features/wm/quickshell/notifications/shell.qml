//@ pragma UseQApplication
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Notifications
import Quickshell.Wayland

import Apos.Notifications

Scope {
    id: service

    readonly property string homeDir: Quickshell.env("HOME")
    readonly property string stateDir: homeDir + "/.local/state/apos/notifications"
    readonly property string livePath: stateDir + "/live.json"
    readonly property string historyPath: stateDir + "/history.json"
    readonly property string quietPath: stateDir + "/quiet.json"
    readonly property string storeBin: homeDir + "/.config/quickshell/notifications/notif_store"
    readonly property string soundPath: homeDir + "/.config/quickshell/notifications/noti.mp3"
    readonly property int maxLive: 100
    readonly property int maxActive: 100
    readonly property int maxHistory: 100
    readonly property int restoreGraceMs: 20000
    readonly property int duplicateWindowSec: 2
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
    readonly property var displayNames: Quickshell.screens.map(function (s) {
        return s.name;
    })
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

    property var recentList: []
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

    // Persistence & Rust store bridge (apos notif_store handles locking, OTP redaction, 4h/24h retention)
    property bool pendingSaveLive: false
    property bool pendingSaveHistory: false
    property bool pendingSaveQuiet: false
    property bool stateLoaded: false
    property string storeOpMode: "load"
    property string storeStdinLine: ""
    property bool queuedStoreWrite: false
    property bool queuedStorePrune: false

    Process {
        id: storeProc
        stdinEnabled: true
        stderr: StdioCollector {}
        stdout: StdioCollector {
            onStreamFinished: {
                var txt = this.text.trim();
                if (!txt)
                    return;
                try {
                    var snap = JSON.parse(txt);
                    service.applyStoreSnapshot(snap, service.storeOpMode === "load");
                } catch (e) {}
            }
        }
        onStarted: {
            if (service.storeOpMode === "write" && service.storeStdinLine !== "")
                write(service.storeStdinLine + "\n");
            service.storeStdinLine = "";
        }
        onExited: {
            if (service.queuedStoreWrite) {
                service.queuedStoreWrite = false;
                service.flushSaves();
            } else if (service.queuedStorePrune) {
                service.queuedStorePrune = false;
                service.runStorePrune();
            }
        }
    }

    Component.onCompleted: runStoreLoad()

    function runStoreLoad() {
        service.storeOpMode = "load";
        service.storeStdinLine = "";
        storeProc.command = [service.storeBin, "load"];
        storeProc.running = true;
    }

    function runStorePrune() {
        if (storeProc.running) {
            service.queuedStorePrune = true;
            return;
        }
        service.storeOpMode = "prune";
        service.storeStdinLine = "";
        storeProc.command = [service.storeBin, "prune"];
        storeProc.running = true;
    }

    function applyStoreSnapshot(snap, initialLoad) {
        if (!snap)
            return;
        if (snap.quiet && initialLoad)
            service.doNotDisturb = snap.quiet.dnd === true;
        if (Array.isArray(snap.history) && (initialLoad || !pendingSaveHistory))
            service.historyList = snap.history.slice(0, service.maxHistory);
        if (Array.isArray(snap.live)) {
            var liveRows = [];
            var loadedRecent = [];
            for (var i = 0; i < snap.live.length; i++) {
                var entry = snap.live[i];
                if (!entry || !entry.key)
                    continue;
                if (entry.toastExpired === true)
                    loadedRecent.push(entry);
                else
                    liveRows.push(entry);
            }
            service.recentList = loadedRecent.slice(0, service.maxActive);
            if (initialLoad && !service.stateLoaded) {
                service.stateLoaded = true;
                if (liveRows.length > 0)
                    restoreRows(liveRows, false);
            }
        } else if (initialLoad) {
            service.stateLoaded = true;
        }
    }

    Timer {
        id: saveDebounce
        interval: 120
        repeat: false
        onTriggered: service.flushSaves()
    }

    Timer {
        id: retentionTimer
        interval: 60000
        repeat: true
        running: true
        onTriggered: service.runStorePrune()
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

    function buildLivePayload() {
        var out = [];
        var seen = ({});
        for (var i = 0; i < toasts.count; i++) {
            var row = toasts.get(i);
            if (row.transient)
                continue;
            var item = persistableRow(row);
            if (item && !seen[item.key]) {
                seen[item.key] = true;
                out.push(item);
            }
        }
        for (var j = 0; j < recentList.length; j++) {
            var rec = recentList[j];
            if (!rec || !rec.key || seen[rec.key])
                continue;
            seen[rec.key] = true;
            out.push(Object.assign({}, rec, {
                toastExpired: true
            }));
        }
        return out;
    }

    function flushSaves() {
        if (!pendingSaveLive && !pendingSaveHistory && !pendingSaveQuiet)
            return;
        if (storeProc.running) {
            queuedStoreWrite = true;
            return;
        }
        var payload = {};
        if (pendingSaveLive) {
            pendingSaveLive = false;
            payload.live = buildLivePayload();
        }
        if (pendingSaveHistory) {
            pendingSaveHistory = false;
            payload.history = service.historyList.slice(0, service.maxHistory);
        }
        if (pendingSaveQuiet) {
            pendingSaveQuiet = false;
            payload.quiet = {
                dnd: service.doNotDisturb
            };
        }
        service.storeOpMode = "write";
        service.storeStdinLine = JSON.stringify(payload);
        storeProc.command = [service.storeBin, "write"];
        storeProc.running = true;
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

    readonly property var rowShape: ({
            key: "",
            originalId: 0,
            senderPid: 0,
            execArgv: "",
            execActions: "",
            actionsJson: "",
            glyph: "",
            transient: false,
            sticky: false,
            hasInlineReply: false,
            inlineReplyPlaceholder: "Reply...",
            progress: -1,
            app: "",
            appIcon: "",
            summary: "",
            body: "",
            bodyRich: "",
            bodyLine: "",
            rawBody: "",
            source: "",
            groupKey: "",
            image: "",
            code: "",
            codes: "",
            link: "",
            urgency: 1,
            expireTimeout: 0,
            duration: 0,
            ts: 0,
            restored_ts: 0,
            restored: false
        })

    readonly property var rowRoles: ["originalId", "senderPid", "execArgv", "execActions", "actionsJson", "glyph", "transient", "sticky", "hasInlineReply", "inlineReplyPlaceholder", "progress", "app", "appIcon", "summary", "body", "rawBody", "bodyRich", "bodyLine", "source", "groupKey", "image", "urgency", "expireTimeout", "duration", "ts", "restored_ts", "code", "codes", "link"]

    function resolveWebAppMeta(source, app, appIcon) {
        var raw = String(source || "").trim();
        var lower = raw.toLowerCase();
        var appLower = String(app || "").trim().toLowerCase();
        var host = lower;
        if (host.indexOf("chrome-") === 0)
            host = host.substring("chrome-".length).split("_")[0];

        var presets = {
            "web.whatsapp.com": {
                name: "WhatsApp",
                icon: "apos-webapp-whatsapp",
                host: "web.whatsapp.com"
            },
            "whatsapp.com": {
                name: "WhatsApp",
                icon: "apos-webapp-whatsapp",
                host: "web.whatsapp.com"
            },
            "com.whatsapp": {
                name: "WhatsApp",
                icon: "apos-webapp-whatsapp",
                host: "web.whatsapp.com"
            },
            "whatsapp": {
                name: "WhatsApp",
                icon: "apos-webapp-whatsapp",
                host: "web.whatsapp.com"
            },
            "gemini.google.com": {
                name: "Gemini",
                icon: "apos-webapp-gemini",
                host: "gemini.google.com"
            },
            "gemini": {
                name: "Gemini",
                icon: "apos-webapp-gemini",
                host: "gemini.google.com"
            },
            "chatgpt.com": {
                name: "ChatGPT",
                icon: "apos-webapp-chatgpt",
                host: "chatgpt.com"
            },
            "chat.openai.com": {
                name: "ChatGPT",
                icon: "apos-webapp-chatgpt",
                host: "chatgpt.com"
            },
            "chatgpt": {
                name: "ChatGPT",
                icon: "apos-webapp-chatgpt",
                host: "chatgpt.com"
            },
            "music.youtube.com": {
                name: "YouTube Music",
                icon: "apos-webapp-youtube-music",
                host: "music.youtube.com"
            },
            "youtube music": {
                name: "YouTube Music",
                icon: "apos-webapp-youtube-music",
                host: "music.youtube.com"
            },
            "youtube-music": {
                name: "YouTube Music",
                icon: "apos-webapp-youtube-music",
                host: "music.youtube.com"
            },
            "x.com": {
                name: "X",
                icon: "apos-webapp-x",
                host: "x.com"
            },
            "twitter.com": {
                name: "X",
                icon: "apos-webapp-x",
                host: "x.com"
            }
        };
        if (presets[host])
            return presets[host];
        if (host === "x" && (appLower === "helium" || appLower === "chromium" || appLower === "google chrome"))
            return {
                name: "X",
                icon: "apos-webapp-x",
                host: "x.com"
            };

        if (host.indexOf(".") > 0 && DesktopEntries && DesktopEntries.applications && DesktopEntries.applications.values) {
            var entries = DesktopEntries.applications.values;
            var prefix = "chrome-" + host + "_";
            for (var i = 0; i < entries.length; i++) {
                var entry = entries[i];
                var eid = String(entry && entry.id || "").toLowerCase();
                if (eid.indexOf(prefix) === 0 || eid === lower) {
                    var icon = /^[a-zA-Z0-9_.-]{1,256}$/.test(String(entry.icon || "")) ? String(entry.icon) : "";
                    return {
                        name: String(entry.name || raw),
                        icon: icon,
                        host: host
                    };
                }
            }
        }
        return {
            name: raw,
            icon: String(appIcon || ""),
            host: ""
        };
    }

    function normaliseRow(row) {
        var qsImg = /^image:\/\/qsimage\/[0-9]+\/[0-9]+$/;
        var out = {};
        for (var k in rowShape) {
            var value = row ? row[k] : undefined;
            if (typeof rowShape[k] === "string")
                out[k] = NotificationHelpers.invoke("bounded", [value, NotificationHelpers.limits.body]);
            else if (typeof rowShape[k] === "number")
                out[k] = typeof value === "number" && isFinite(value) ? value : rowShape[k];
            else
                out[k] = value === true;
        }
        out.app = out.app.slice(0, NotificationHelpers.limits.appName);
        out.summary = out.summary.slice(0, NotificationHelpers.limits.summary);
        out.source = out.source.slice(0, NotificationHelpers.limits.source);
        out.appIcon = /^[a-zA-Z0-9_.-]{1,256}$/.test(out.appIcon) ? out.appIcon : "";
        var webMeta = resolveWebAppMeta(out.source, out.app, out.appIcon);
        if (webMeta.name)
            out.source = webMeta.name.slice(0, NotificationHelpers.limits.source);
        if (!out.appIcon && webMeta.icon && /^[a-zA-Z0-9_.-]{1,256}$/.test(webMeta.icon))
            out.appIcon = webMeta.icon;
        out.link = NotificationHelpers.invoke("httpUrl", [out.link]);
        out.glyph = NotificationHelpers.invoke("glyph", [out.glyph]);
        var argv = NotificationHelpers.invoke("execArgv", [out.execArgv]);
        out.execArgv = argv ? JSON.stringify(argv) : "";
        var actions = NotificationHelpers.invoke("execActions", [out.execActions]);
        out.execActions = actions ? JSON.stringify(actions) : "";
        out.progress = out.progress < 0 ? -1 : (out.progress > 100 ? 100 : out.progress);
        out.codes = out.codes ? out.codes.split(" ").slice(0, NotificationHelpers.limits.codes).join(" ") : "";
        out.image = qsImg.test(out.image) ? out.image : NotificationHelpers.invoke("imagePath", [out.image]);
        out.bodyRich = NotificationHelpers.invoke("render", [out.body]);
        out.bodyLine = NotificationHelpers.invoke("oneLine", [out.body]);
        out.groupKey = NotificationHelpers.invoke("regroup", [out.app, webMeta.host || out.source, out.key]);
        return out;
    }

    function snapshotNotification(n, key) {
        var qsImg = /^image:\/\/qsimage\/[0-9]+\/[0-9]+$/;
        var expire = Number(n.expireTimeout || 0);
        if (!isFinite(expire) || expire < 0)
            expire = 0;

        var img = NotificationHelpers.invoke("bounded", [n.image, 256]);
        var named = "";
        if (img.indexOf("image://icon/") === 0 && !/^image:\/\/icon\/(?:\/|file:)/i.test(img)) {
            named = img.substring("image://icon/".length);
            img = "";
        } else if (!qsImg.test(img)) {
            img = NotificationHelpers.invoke("imagePath", [n.image]);
        }

        var hints = n.hints || {};
        if (!img)
            img = NotificationHelpers.invoke("imagePath", [hints["image-path"] || ""]);
        var raw = {
            app: NotificationHelpers.invoke("bounded", [n.appName, NotificationHelpers.limits.appName]),
            summary: NotificationHelpers.invoke("bounded", [n.summary, NotificationHelpers.limits.summary]),
            body: NotificationHelpers.invoke("bounded", [n.body, NotificationHelpers.limits.body])
        };
        var id = NotificationHelpers.invoke("identify", [raw.app, raw.summary, raw.body]);
        var found = NotificationHelpers.invoke("scan", [id.summary, id.body]);

        var argv = NotificationHelpers.invoke("execArgv", [hints["apos-exec-argv"] !== undefined ? hints["apos-exec-argv"] : hints["omarchy-exec-argv"]]);
        var execActions = NotificationHelpers.invoke("execActions", [hints["apos-actions"] !== undefined ? hints["apos-actions"] : hints["omarchy-actions"]]);
        var glyph = hints["apos-glyph"] !== undefined ? hints["apos-glyph"] : hints["omarchy-glyph"];
        var sticky = hints["apos-sticky"] === true || hints["apos-sticky"] === 1 || hints["omarchy-sticky"] === true || hints["omarchy-sticky"] === 1;
        var rawProg = hints["value"] !== undefined ? hints["value"] : hints["progress"];
        var prog = (rawProg === undefined || rawProg === null || rawProg === "" || !isFinite(Number(rawProg))) ? -1 : Math.max(0, Math.min(100, Math.round(Number(rawProg))));

        var senderActions = [];
        var list = n.actions || [];
        for (var i = 0; i < list.length && senderActions.length < NotificationHelpers.limits.actions; i++) {
            var a = list[i];
            if (!a)
                continue;
            var aid = String(a.identifier || a.id || "").slice(0, NotificationHelpers.limits.actionId);
            var atext = String(a.text || "").slice(0, NotificationHelpers.limits.actionLabel);
            if (!aid || aid === "default" || aid === "settings" || !atext.trim())
                continue;
            senderActions.push({
                id: aid,
                text: atext
            });
        }

        return normaliseRow({
            key: key,
            originalId: Number(n.id || 0) || 0,
            senderPid: Number(hints["sender-pid"] || 0) || 0,
            execArgv: argv ? JSON.stringify(argv) : "",
            execActions: execActions ? JSON.stringify(execActions) : "",
            actionsJson: senderActions.length ? JSON.stringify(senderActions) : "",
            glyph: glyph,
            transient: hints["transient"] === true || hints["transient"] === 1,
            sticky: sticky,
            hasInlineReply: n.hasInlineReply === true,
            inlineReplyPlaceholder: NotificationHelpers.invoke("bounded", [n.inlineReplyPlaceholder || "Reply...", 128]),
            progress: prog,
            app: raw.app,
            appIcon: NotificationHelpers.invoke("bounded", [n.appIcon || named || n.desktopEntry, 256]),
            summary: id.summary,
            body: id.body,
            rawBody: raw.body,
            source: id.source,
            code: found.code,
            codes: found.codes,
            link: found.link,
            image: img,
            urgency: typeof n.urgency === "number" ? n.urgency : NotificationUrgency.Normal,
            expireTimeout: expire,
            ts: Date.now() / 1000
        });
    }

    function applyRow(index, row) {
        var current = toasts.get(index);
        for (var i = 0; i < rowRoles.length; i++) {
            var role = rowRoles[i];
            if (current[role] !== row[role])
                toasts.setProperty(index, role, row[role]);
        }
    }

    function isDuplicateRow(row, shown) {
        if (!row || !shown || Math.abs(row.ts - shown.ts) > service.duplicateWindowSec)
            return false;
        var cols = ["app", "source", "summary", "body", "execArgv", "execActions"];
        for (var i = 0; i < cols.length; i++) {
            if (row[cols[i]] !== shown[cols[i]])
                return false;
        }
        return true;
    }

    function persistableRow(row) {
        if (!row || !row.key)
            return null;
        return {
            key: row.key,
            originalId: row.originalId || 0,
            senderPid: row.senderPid || 0,
            execArgv: row.execArgv || "",
            execActions: row.execActions || "",
            actionsJson: row.actionsJson || "",
            glyph: row.glyph || "",
            sticky: row.sticky === true,
            progress: typeof row.progress === "number" ? row.progress : -1,
            app: row.app || "",
            appIcon: row.appIcon || "",
            summary: row.summary || "",
            body: row.body || "",
            rawBody: row.rawBody || "",
            source: row.source || "",
            code: row.code || "",
            image: row.image || "",
            urgency: row.urgency !== undefined ? row.urgency : 1,
            ts: row.ts || (Date.now() / 1000),
            restored_ts: Number(row.restored_ts || 0) || 0
        };
    }

    function appendHistoryEntry(entry, reason, closedTs) {
        if (!entry || !entry.key)
            return;
        var out = Object.assign({}, entry);
        delete out.toastExpired;
        out.closed_ts = closedTs || (Date.now() / 1000);
        out.closed_reason = reason || "dismissed";

        var filtered = [];
        for (var i = 0; i < historyList.length; i++) {
            if (historyList[i].key !== out.key)
                filtered.push(historyList[i]);
        }
        filtered.unshift(out);
        historyList = filtered.slice(0, service.maxHistory);
        saveSoon("history");
    }

    function addToHistory(row, reason) {
        if (!row || row.transient)
            return;
        var entry = persistableRow(row);
        if (!entry)
            return;
        appendHistoryEntry(entry, reason, Date.now() / 1000);
    }

    function addToRecent(row) {
        if (!row || row.transient)
            return;
        var entry = persistableRow(row);
        if (!entry)
            return;
        entry.toastExpired = true;

        var filtered = [];
        for (var i = 0; i < recentList.length; i++) {
            var cur = recentList[i];
            if (!cur || cur.key === entry.key)
                continue;
            if (entry.originalId > 0 && Number(cur.originalId) === Number(entry.originalId))
                continue;
            filtered.push(cur);
        }
        filtered.unshift(entry);
        recentList = filtered.slice(0, service.maxActive);
        saveSoon("live");
    }

    function findRecentIndex(idStr) {
        var needle = String(idStr || "");
        if (!needle)
            return -1;
        for (var i = 0; i < recentList.length; i++) {
            if (String(recentList[i].key) === needle)
                return i;
        }
        var numId = Number(needle);
        if (numId > 0) {
            for (var j = 0; j < recentList.length; j++) {
                if (Number(recentList[j].originalId) === numId)
                    return j;
            }
        }
        return -1;
    }

    function removeFromRecentAt(idx) {
        if (idx < 0 || idx >= recentList.length)
            return null;
        var copy = recentList.slice();
        var removed = copy.splice(idx, 1)[0];
        recentList = copy;
        saveSoon("live");
        return removed;
    }

    function removeRecentByOriginalId(idVal) {
        var target = Number(idVal);
        if (!target)
            return;
        var idx = findRecentIndex(String(target));
        if (idx >= 0)
            removeFromRecentAt(idx);
    }

    function closeToast(key, reason, dismissRemote) {
        var idx = indexForKey(key);
        if (idx < 0)
            return false;
        var row = toasts.get(idx);
        var copy = {};
        for (var k in rowShape)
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

        if (reason === "expired")
            addToRecent(copy);
        else if (reason !== "replaced")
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

    property var clearAllKeys: new Set()
    readonly property bool clearingAll: {
        if (!clearAllKeys.size || !toasts.count)
            return false;
        for (var i = 0; i < toasts.count; i++)
            if (!clearAllKeys.has(String(toasts.get(i).key)))
                return false;
        return true;
    }
    property string clearAllReason: "dismissed"

    Timer {
        id: clearAllTimer
        repeat: false
        onTriggered: service.finishClearAll()
    }

    function drainRecentToHistory(reason, keys) {
        var list = recentList.filter(entry => keys.has(String(entry.key)));
        if (list.length === 0)
            return;
        var nowSec = Date.now() / 1000;
        recentList = recentList.filter(entry => !keys.has(String(entry.key)));
        for (var i = list.length - 1; i >= 0; i--)
            appendHistoryEntry(list[i], reason || "dismissed", nowSec);
        saveSoon("live");
    }

    function finishClearAll() {
        clearAllTimer.stop();
        var keys = service.clearAllKeys;
        service.clearAllKeys = new Set();
        var reason = service.clearAllReason || "dismissed";
        for (var key of keys)
            closeToast(key, reason, true);
        drainRecentToHistory(reason, keys);
    }

    function clearAll(reason, immediate) {
        var keys = recentList.map(entry => String(entry.key));
        for (var i = 0; i < toasts.count; i++)
            keys.push(String(toasts.get(i).key));
        clearBatch(keys, reason, immediate);
    }

    function clearBatch(keys, reason, immediate) {
        var pending = new Set(service.clearAllKeys);
        for (var key of keys)
            pending.add(key);
        service.clearAllReason = reason || "dismissed";
        var changed = pending.size !== service.clearAllKeys.size;
        service.clearAllKeys = pending;
        var lastToast = -1;
        for (var i = 0; i < toasts.count; i++)
            if (pending.has(String(toasts.get(i).key)))
                lastToast = i;
        if (immediate || lastToast < 0) {
            finishClearAll();
            return;
        }
        if (changed || !clearAllTimer.running) {
            clearAllTimer.interval = 180 + Math.min(4, lastToast) * 35;
            clearAllTimer.restart();
        }
    }

    function enforceMaxLive() {
        while (toasts.count >= service.maxLive) {
            var oldest = toasts.get(toasts.count - 1);
            closeToast(String(oldest.key), "overflow", true);
        }
    }

    function findDuplicateKey(row) {
        for (var i = 0; i < toasts.count; i++) {
            var cur = toasts.get(i);
            if (isDuplicateRow(row, cur))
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
            var entry = entries[i];
            if (!entry || !entry.key)
                continue;
            var row = normaliseRow(entry);
            var found = NotificationHelpers.invoke("scan", [row.summary, row.body]);
            row.link = found.link;
            row = normaliseRow(row);
            row.duration = row.urgency === 2 || row.sticky ? 0 : service.restoreGraceMs;
            row.restored = true;
            if (!row.originalId)
                row.originalId = service.nextFallbackId++;
            if (indexForKey(row.key) >= 0) {
                if (!isReplay)
                    continue;
                row.key = nextKey();
                var replayMeta = resolveWebAppMeta(row.source, row.app, row.appIcon);
                row.groupKey = NotificationHelpers.invoke("regroup", [row.app, replayMeta.host || row.source, row.key]);
            }
            showRow(row);
        }
    }

    function replayHistory() {
        var items = historyList.slice(0, 6);
        if (items.length === 0) {
            var key = nextKey();
            var row = normaliseRow({
                key: key,
                originalId: service.nextFallbackId++,
                app: "apos-notify",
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
        var latest = Object.assign({}, copy.shift());
        latest.restored_ts = Date.now() / 1000;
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
                var row = snapshotNotification(n, key);
                row.duration = service.durationFor(row);
                applyRow(idx, row);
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
        var existingKey = keyByNotification(n);
        if (existingKey) {
            queueUpdate(existingKey);
            return;
        }

        // Also match replaces_id if a distinct QObject carries the same id
        if (Number(n.id) > 0) {
            removeRecentByOriginalId(n.id);
            var sameIdIdx = indexForOriginalId(n.id);
            if (sameIdIdx >= 0) {
                var oldKey = String(toasts.get(sameIdIdx).key);
                var oldRef = refs[oldKey];
                if (oldRef && oldRef !== n) {
                    n.tracked = true;
                    refs[oldKey] = n;
                    watchNotification(n, oldKey);
                }
                var updated = snapshotNotification(n, oldKey);
                updated.duration = durationFor(updated);
                applyRow(sameIdIdx, updated);
                saveSoon("live");
                return;
            }
        }

        var key = nextKey();
        var row = snapshotNotification(n, key);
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
            applyRow(dupIdx, row);
            if (oldDupRef && oldDupRef !== n) {
                try {
                    oldDupRef.close();
                } catch (e) {}
            }
            saveSoon("live");
            return;
        }

        var quiet = NotificationHelpers.invoke("quietReason", [row.app, Number(row.urgency), row.code, doNotDisturb, fullscreenOn(targetDisplayName)]);
        if (quiet !== "") {
            if (!NotificationHelpers.invoke("isEphemeral", [row.app, row.transient]))
                addToRecent(row);
            try {
                n.dismiss();
            } catch (e) {}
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
        var webMeta = resolveWebAppMeta(row.source, row.app, row.appIcon);
        if (webMeta.host) {
            var hostNeedle = "chrome-" + webMeta.host.toLowerCase() + "_";
            for (var w = 0; w < tls.length; w++) {
                var wIpc = tls[w].lastIpcObject || {};
                var wCls = String(wIpc.class || "").toLowerCase();
                if (wCls.indexOf(hostNeedle) === 0 && wIpc.address) {
                    Hyprland.dispatch("focuswindow address:" + wIpc.address);
                    return true;
                }
            }
        }
        var candidates = [String(row.source || "").toLowerCase(), String(row.appIcon || "").toLowerCase(), String(row.app || "").toLowerCase()];
        for (var c = 0; c < candidates.length; c++) {
            var needle = candidates[c];
            if (!needle)
                continue;
            for (var j = 0; j < tls.length; j++) {
                var tIpc = tls[j].lastIpcObject || {};
                var cls = String(tIpc.class || "").toLowerCase();
                var title = String(tIpc.title || "").toLowerCase();
                var matched = needle.length === 1 ? (cls === needle || title === needle) : ((cls && (cls === needle || cls.indexOf(needle) >= 0)) || (title && title.indexOf(needle) >= 0));
                if (matched) {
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
        var argv = NotificationHelpers.invoke("execArgv", [row.execArgv]);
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
            NotificationHelpers.openExternalUrl(row.link);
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
        var list = NotificationHelpers.invoke("execActions", [row.execActions]) || [];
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

    // IPC API for keybinds, bar, notif_popup, and apos-notify-ctl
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
            if (idx >= 0)
                return service.closeToast(String(toasts.get(idx).key), "dismissed", true) ? "ok" : "none";
            var recIdx = service.findRecentIndex(idStr);
            if (recIdx < 0)
                return "none";
            var removed = service.removeFromRecentAt(recIdx);
            if (removed)
                service.appendHistoryEntry(removed, "dismissed", Date.now() / 1000);
            return removed ? "ok" : "none";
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

        function dismissKeys(encoded: string): string {
            var keys;
            try {
                keys = JSON.parse(decodeURIComponent(encoded));
            } catch (error) {
                return "invalid keys";
            }
            if (!Array.isArray(keys) || keys.some(key => typeof key !== "string" || !key))
                return "invalid keys";
            service.clearBatch(keys, "dismissed");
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
            if (idx >= 0)
                return service.activateToast(String(toasts.get(idx).key)) ? "ok" : "none";
            var recIdx = service.findRecentIndex(idStr);
            if (recIdx < 0)
                return "none";
            var rec = service.removeFromRecentAt(recIdx);
            if (!rec)
                return "none";
            var argv = NotificationHelpers.invoke("execArgv", [rec.execArgv]);
            if (argv)
                Quickshell.execDetached(argv);
            else if (!service.focusAppOrWindow(rec) && rec.link)
                NotificationHelpers.openExternalUrl(rec.link);
            service.appendHistoryEntry(rec, "activated", Date.now() / 1000);
            return "ok";
        }

        function invokeAction(n: int): string {
            if (toasts.count === 0)
                return "none";
            var row = toasts.get(0);
            var key = String(row.key);
            var acts = [];
            try {
                acts = JSON.parse(String(row.actionsJson || "[]"));
            } catch (e) {}
            var list = NotificationHelpers.invoke("deeds", [row.codes || row.code, row.execActions, acts]);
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
            if (idx >= 0) {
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
            var recIdx = service.findRecentIndex(idStr);
            if (recIdx < 0)
                return "none";
            var rec = recentList[recIdx];
            if (kindOrId.indexOf("code:") === 0) {
                Quickshell.execDetached(["wl-copy", kindOrId.slice(5)]);
                return "ok";
            }
            if (kindOrId.indexOf("exec:") === 0) {
                var list = NotificationHelpers.invoke("execActions", [rec.execActions]) || [];
                var execIdx = Number(kindOrId.slice(5));
                if (execIdx >= 0 && execIdx < list.length) {
                    Quickshell.execDetached(list[execIdx].argv);
                    var removed = service.removeFromRecentAt(recIdx);
                    if (removed)
                        service.appendHistoryEntry(removed, "action", Date.now() / 1000);
                    return "ok";
                }
            }
            return "none";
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
            return String(toasts.count + service.recentList.length);
        }

        function listActive(): string {
            return JSON.stringify(service.buildLivePayload());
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
                for (var i = 0; i < toasts.count; i++) {
                    var row = toasts.get(i);
                    rows.push({
                        key: row.key,
                        group: row.groupKey || "",
                        source: row.source || "",
                        app: row.app || "",
                        height: surface.cardHeights[row.key] || 56,
                        width: surface.cardWidths[row.key] || 280
                    });
                }
                var openDeck = service.keyboardMode ? null : (service.openDeck || null);
                return NotificationHelpers.invoke("layout", [rows, service.expanded || service.keyboardMode, openDeck]);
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
            WlrLayershell.keyboardFocus: service.keyboardMode ? WlrKeyboardFocus.Exclusive : (focusable && deckHover.hovered ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None)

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
                            color: service.doNotDisturb || dndMouse.containsMouse ? theme.accent : (theme.glassEnabled ? Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0.85) : theme.bg)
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
                            color: clearMouse.containsMouse ? theme.accent : (theme.glassEnabled ? Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0.85) : theme.bg)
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
                            place: surface.layoutData.placements[itemKey] || ({
                                    y: 0,
                                    scale: 1,
                                    opacity: 1,
                                    z: 1,
                                    front: true,
                                    hidden: false
                                })
                            actions: {
                                var refObj = service.refs[itemKey];
                                if (refObj && refObj.actions) {
                                    var out = [];
                                    for (var i = 0; i < refObj.actions.length; i++) {
                                        var a = refObj.actions[i];
                                        if (a && a.identifier !== "default" && a.identifier !== "settings")
                                            out.push({
                                                id: a.identifier,
                                                text: a.text
                                            });
                                    }
                                    return out;
                                }
                                return [];
                            }
                            expanded: service.expanded || service.keyboardMode
                            sole: toasts.count === 1
                            paused: deckHover.hovered || hovered || service.expanded || service.keyboardMode
                            selected: service.keyboardMode && service.keyboardKey === itemKey
                            leaving: service.clearAllKeys.has(itemKey)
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
