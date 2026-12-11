pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls.Basic as Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

// Apos Books chat drawer: right-edge resident panel over the apos-book
// daemon (newline JSON-RPC on $XDG_RUNTIME_DIR/apostrophe-tutor.sock).
// Two socket connections: main (chat, serial) and telemetry (GPU polls
// and warm-ups, so they never queue behind a long generation). Streamed
// tokens are counted, never rendered: only verified hint steps appear.
Scope {
    id: root

    readonly property string homeDir: Quickshell.env("HOME") || "/home/parazeeknova"
    readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || "/run/user/1000"
    readonly property string socketPath: runtimeDir + "/apostrophe-tutor.sock"
    readonly property string fontName: "FiraCode Nerd Font"
    readonly property string pagesCacheDir: homeDir + "/.cache/quickshell/apos_pages"
    readonly property var levelNames: ["Signpost", "Recall", "Concept pointer", "Partial step", "Worked sub-step", "Full answer"]
    readonly property var stageOrder: ["routing", "retrieving", "generating", "verifying"]
    readonly property var stageLabels: ({
            "routing": "Routing question",
            "retrieving": "Searching the book",
            "generating": "Writing the hint",
            "verifying": "Checking every citation"
        })

    signal requestClose
    signal requestOpen
    signal requestToggle

    property bool open: true
    property string focusScreen: Hyprland.focusedMonitor?.name ?? Quickshell.screens[0]?.name ?? ""

    // ---- persisted UI state (book choice, per-book session, preview) ----
    property int lastBookId: 0
    property var sessionsByBook: ({})
    property bool previewOpen: true

    FileView {
        id: stateLoad

        path: "file://" + root.homeDir + "/.cache/quickshell/apos_state.json"
        printErrors: false
        onLoaded: {
            try {
                var data = JSON.parse(text());
                if (data.lastBookId)
                    root.lastBookId = data.lastBookId;
                if (data.sessionsByBook)
                    root.sessionsByBook = data.sessionsByBook;
                if (data.previewOpen !== undefined)
                    root.previewOpen = data.previewOpen;
                if (data.darkReader !== undefined)
                    root.darkReader = data.darkReader;
            } catch (e) {}
        }
    }

    FileView {
        id: stateSave

        path: "file://" + root.homeDir + "/.cache/quickshell/apos_state.json"
        preload: false
        printErrors: false
    }

    function saveState() {
        stateSave.setText(JSON.stringify({
            "lastBookId": root.lastBookId,
            "sessionsByBook": root.sessionsByBook,
            "previewOpen": root.previewOpen,
            "darkReader": root.darkReader
        }));
    }

    // ---- daemon client state ----
    property bool connected: false
    property bool teleConnected: false
    property bool bootstrapped: false
    property bool bootInFlight: false
    property bool daemonStartTried: false
    property int retrySecs: 1
    property string statusLine: "connecting to tutor daemon…"
    property bool statusIsError: false
    property var pending: ({})
    property int nextId: 1
    property int askId: 0
    property int ingestId: 0

    // ---- books / cursor / preview ----
    property var books: []
    property var activeBook: null
    property int pendingBookId: 0
    property string bookSource: ""
    property var anchorsList: []
    property int cursorOrd: 0
    property string cursorLabel: ""
    property int previewOrd: 0
    property int previewNonce: 0
    property int previewReqOrd: 0
    property bool previewReady: false
    property string previewSource: ""
    property bool previewLoading: false
    property bool previewTextLoading: false
    property bool readerIsZathura: true
    property int sessionId: 0
    property var messages: []
    property bool stickBottom: true
    property int loadToken: 0
    property bool chatBusy: false
    property var messagesByBook: ({})
    property var highlightsByBook: ({})
    property var scannedBooks: ({})
    // Cache raw `book.page` payloads (not rendered HTML) so citation
    // highlights and the locked horizon can be repainted without a
    // second RPC when the session or cursor changes.
    property var pageDataCache: ({})
    property var pageTextCache: ({})

    // ---- ask / streaming state ----
    property bool asking: false
    property string askStage: ""
    property int askLevel: 0
    property int askTokens: 0
    property int askStartedAt: 0
    property int askElapsedMs: 0
    property int lastLevel: -1
    property string lastIntent: ""
    property string lastQuestion: ""
    property bool pendingCheckpoint: false
    property int rejectedOpenFor: -1

    // ---- telemetry ----
    property string gpuState: "offline"
    property int freeVramMb: -1
    property string tutorRuntime: ""
    property int lastWarmAt: 0

    // ---- composer extras ----
    property string pendingSelection: ""
    property string focusQuoteLabel: ""
    property string focusQuote: ""
    // Set by the visible screen's delegate (ids are delegate-scoped).
    property var activeComposer: null
    property var activeFlick: null
    property var activePageScroll: null
    property bool previewFailed: false
    property bool previewTextMode: false
    property bool darkReader: true
    property string previewText: ""
    property bool previewHeld: false
    property int lastPreviewOrd: 0
    property var thumbsReady: ({})
    property var thumbsFailed: ({})
    property var highlightChunks: ({})
    property var thumbQueue: []
    property int thumbBusyBook: -1
    property int thumbBusyOrd: -1
    property bool thumbScanBusy: false
    property string textReqKey: ""
    property string textProcKey: ""

    function setStatus(text, isError) {
        root.statusLine = text;
        root.statusIsError = !!isError;
    }

    function shortTitle(book) {
        if (!book)
            return "";
        var title = String(book.title || "");
        var cut = title.replace(/\s*\([^)]*\)\s*$/, "");
        return cut.length > 0 ? cut : title;
    }

    function isPdfBook() {
        return String(root.activeBook?.format || "").toLowerCase() === "pdf";
    }

    // PDF anchors are printed folios; EPUB anchors are already named
    // chapters/pages (`PART I · III · 2`). Never slap a page prefix on
    // an EPUB label.
    function pageLabel(ord) {
        var label = root.labelForOrd(ord);
        return root.isPdfBook() ? "p. " + label : label;
    }

    function citationLabel(label) {
        var clean = String(label || "").replace(/^p\.\s*/i, "");
        return root.isPdfBook() ? "p. " + clean : clean;
    }

    function bookKey(bookId, ord) {
        return String(bookId) + ":" + String(ord);
    }

    function escapeHtml(text) {
        return String(text || "").replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    }

    function normalizeLabel(label) {
        var s = String(label || "").trim().toLowerCase();
        var stripped = s.replace(/^(p\.|page)\s*/, "");
        return stripped.trim();
    }

    function labelForOrd(ord) {
        for (var i = 0; i < anchorsList.length; i++) {
            if (anchorsList[i].ord === ord)
                return String(anchorsList[i].label);
        }
        return String(ord);
    }

    function ordForLabel(label) {
        var want = normalizeLabel(label);
        var bestAtOrBeforeCursor = -1;
        var bestOverall = -1;
        for (var i = 0; i < anchorsList.length; i++) {
            if (normalizeLabel(anchorsList[i].label) === want) {
                bestOverall = anchorsList[i].ord;
                if (anchorsList[i].ord <= cursorOrd)
                    bestAtOrBeforeCursor = anchorsList[i].ord;
            }
        }
        if (bestAtOrBeforeCursor > 0)
            return bestAtOrBeforeCursor;
        if (bestOverall > 0)
            return bestOverall;
        var parsed = parseInt(want);
        return isNaN(parsed) ? 0 : parsed;
    }

    function minOrd() {
        return anchorsList.length > 0 ? anchorsList[0].ord : 1;
    }

    function maxOrd() {
        if (anchorsList.length > 0)
            return anchorsList[anchorsList.length - 1].ord;
        return Math.max(cursorOrd, previewOrd, 1);
    }

    // ---- socket plumbing ----

    function rpc(sock, method, params, onDone) {
        if (!sock.connected)
            return false;
        var id = root.nextId++;
        root.pending[id] = {
            "method": method,
            "onDone": onDone
        };
        sock.write(JSON.stringify({
            "id": id,
            "method": method,
            "params": params || {}
        }) + "\n");
        sock.flush();
        return true;
    }

    function handleLine(line) {
        var msg;
        try {
            msg = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (msg.event) {
            if (msg.id === root.askId) {
                if (msg.stage === "token") {
                    root.askTokens += String(msg.data?.text || "").length;
                } else {
                    root.askStage = String(msg.stage || "");
                    if (msg.data?.level !== undefined)
                        root.askLevel = msg.data.level;
                }
            } else if (msg.id === root.ingestId) {
                root.setStatus("ingesting · " + String(msg.stage || "") + "…", false);
            }
            return;
        }
        var entry = root.pending[msg.id];
        if (!entry)
            return;
        var copy = Object.assign({}, root.pending);
        delete copy[msg.id];
        root.pending = copy;
        if (msg.error)
            entry.onDone(null, String(msg.error.message || "daemon error"));
        else
            entry.onDone(msg.result, null);
    }

    function connectSockets() {
        if (!sockMain.connected)
            sockMain.connected = true;
        if (!sockTele.connected)
            sockTele.connected = true;
    }

    function scheduleReconnect() {
        retryTimer.interval = retrySecs * 1000;
        retryTimer.restart();
        retrySecs = Math.min(8, retrySecs * 2);
    }

    Timer {
        id: retryTimer

        repeat: false
        onTriggered: root.connectSockets()
    }

    Socket {
        id: sockMain

        path: root.socketPath
        connected: false
        parser: SplitParser {
            onRead: message => root.handleLine(message)
        }
        onConnectedChanged: {
            root.connected = connected;
            if (connected) {
                root.retrySecs = 1;
                root.daemonStartTried = false;
                if (!root.bootstrapped && !root.bootInFlight)
                    root.bootstrap();
                root.pollGpu();
            } else {
                root.bootstrapped = false;
                root.setStatus("connection lost · reconnecting…", true);
                root.scheduleReconnect();
            }
        }
        onError: {
            root.setStatus("tutor daemon unreachable", true);
            if (!root.daemonStartTried) {
                root.daemonStartTried = true;
                startDaemonProc.running = false;
                startDaemonProc.running = true;
                root.setStatus("starting tutor daemon…", false);
            }
            root.scheduleReconnect();
        }
    }

    Socket {
        id: sockTele

        path: root.socketPath
        connected: false
        parser: SplitParser {
            onRead: message => root.handleLine(message)
        }
        onConnectedChanged: {
            root.teleConnected = connected;
            if (connected)
                root.pollGpu();
        }
        onError: root.scheduleReconnect()
    }

    Process {
        id: startDaemonProc

        command: ["systemctl", "--user", "start", "apos-book.service"]
    }

    Timer {
        id: gpuPollTimer

        interval: 2500
        repeat: true
        running: root.teleConnected
        triggeredOnStart: false
        onTriggered: root.pollGpu()
    }

    function pollGpu() {
        root.rpc(sockTele, "gpu.status", {}, function (result, err) {
            if (err || !result)
                return;
            root.gpuState = String(result.state || "cold");
            root.freeVramMb = result.free_vram_mb !== undefined && result.free_vram_mb !== null ? result.free_vram_mb : -1;
            root.tutorRuntime = String(result.runtime || "");
            if (root.asking)
                root.gpuState = result.state === "cold" ? "warming" : String(result.state);
        });
    }

    function warm() {
        var now = Date.now();
        if (now - root.lastWarmAt < 8000)
            return;
        root.lastWarmAt = now;
        root.rpc(sockTele, "daemon.warm", {}, function (result, err) {
            if (!err && result)
                root.gpuState = String(result.state || root.gpuState);
        });
    }

    // ---- bootstrap / book loading ----

    function bootstrap() {
        root.bootInFlight = true;
        root.rpc(sockMain, "ping", {}, function (result, err) {
            root.bootInFlight = false;
            if (err) {
                root.setStatus("daemon error: " + err, true);
                return;
            }
            root.bootstrapped = true;
            root.setStatus("", false);
            root.refreshBooks();
            root.warm();
            root.captureSelection(true);
        });
    }

    function refreshBooks() {
        root.rpc(sockMain, "books.list", {}, function (result, err) {
            if (err) {
                root.setStatus("books: " + err, true);
                return;
            }
            root.books = Array.isArray(result) ? result : [];
            if (root.books.length === 0) {
                root.activeBook = null;
                root.setStatus("no ingested books · use ingest or apos-book ingest <path>", false);
                return;
            }
            var wanted = root.lastBookId;
            var pick = root.books.find(b => b.id === wanted) || root.books[0];
            if (root.pendingBookId === pick.id)
                return;
            var stale = root.activeBook && pick.id === root.activeBook.id && pick.anchor_count !== undefined && root.anchorsList.length !== pick.anchor_count;
            if (!root.activeBook || root.activeBook.id !== pick.id || stale)
                root.loadBook(pick.id);
            else
                root.activeBook = pick;
        });
    }

    // Switching books is staged: the transcript and preview stay on
    // screen (cached or dimmed) until the new book's data lands, so the
    // drawer never flashes an empty shell between RPCs.
    function clearBookCaches(bookId) {
        var prefix = String(bookId) + ":";
        var pages = Object.assign({}, root.pageDataCache);
        var texts = Object.assign({}, root.pageTextCache);
        var key;
        for (key in pages) {
            if (key.indexOf(prefix) === 0)
                delete pages[key];
        }
        for (key in texts) {
            if (key.indexOf(prefix) === 0)
                delete texts[key];
        }
        root.pageDataCache = pages;
        root.pageTextCache = texts;
    }

    function loadBook(bookId) {
        var token = ++root.loadToken;
        var previousBookId = root.activeBook ? root.activeBook.id : 0;
        root.pendingBookId = bookId;
        root.chatBusy = true;
        root.thumbQueue = [];
        root.lastLevel = -1;
        root.pendingCheckpoint = false;
        root.lastQuestion = "";
        root.focusQuote = "";
        if (root.messagesByBook[bookId] !== undefined) {
            root.messages = root.messagesByBook[bookId];
            root.highlightChunks = root.highlightsByBook[bookId] || ({});
            root.chatBusy = false;
        }
        root.rpc(sockMain, "book.info", {
            "book_id": bookId
        }, function (result, err) {
            if (token !== root.loadToken)
                return;
            root.pendingBookId = 0;
            if (err || !result) {
                root.chatBusy = false;
                root.setStatus("book: " + (err || "not found"), true);
                return;
            }
            var row = root.books.find(b => b.id === bookId) || null;
            var format = String(result.format || "").toLowerCase();
            if (previousBookId === result.id && row && row.anchor_count !== undefined && row.anchor_count !== root.anchorsList.length)
                root.clearBookCaches(result.id); // re-ingested: old ords moved
            if (previousBookId !== result.id) {
                // Never paint the previous book's page under the new
                // book's label, even for the one or two frames before
                // the cached/new render lands.
                root.previewSource = "";
                root.previewReady = false;
                root.previewText = "";
            }
            root.activeBook = {
                "id": result.id,
                "title": result.title,
                "author": result.author,
                "format": result.format,
                "current_ord": result.current_ord,
                "offset": row ? row.offset : 0,
                "domain": row ? row.domain : ""
            };
            root.bookSource = String(result.source_path || "");
            root.anchorsList = Array.isArray(result.anchors) ? result.anchors : [];
            root.lastBookId = bookId;
            root.saveState();
            // book.info already carries the cursor; no extra round trip.
            root.cursorOrd = result.current_ord;
            root.cursorLabel = root.labelForOrd(result.current_ord);
            root.previewOrd = root.cursorOrd;
            if (format === "pdf")
                root.scanThumbs();
            root.renderPreview();
            root.loadSession(bookId, token);
        });
    }

    function loadSession(bookId, token) {
        root.chatBusy = true;
        var remembered = root.sessionsByBook[bookId] || 0;
        if (remembered > 0) {
            root.fetchSession(bookId, remembered, token, null);
            return;
        }
        root.listSessions(bookId, token);
    }

    function listSessions(bookId, token) {
        root.rpc(sockMain, "sessions.list", {
            "book_id": bookId
        }, function (result, err) {
            if (token !== root.loadToken)
                return;
            if (err) {
                root.chatBusy = false;
                root.setStatus("sessions: " + err, true);
                return;
            }
            var list = Array.isArray(result) ? result : [];
            if (list.length === 0) {
                root.applySession(bookId, 0, [], token);
                return;
            }
            // Newest first, remembered session prioritized; empty orphan
            // sessions (raced first asks create them) are skipped.
            var remembered = root.sessionsByBook[bookId] || 0;
            var ordered = list.slice().sort((a, b) => {
                if (a.id === remembered)
                    return -1;
                if (b.id === remembered)
                    return 1;
                return b.id - a.id;
            });
            root.pickSession(bookId, ordered, 0, token);
        });
    }

    function pickSession(bookId, ordered, idx, token) {
        if (token !== root.loadToken)
            return;
        if (idx >= ordered.length) {
            root.applySession(bookId, 0, [], token);
            return;
        }
        root.fetchSession(bookId, ordered[idx].id, token, {
            "ordered": ordered,
            "idx": idx
        });
    }

    function fetchSession(bookId, sessionId, token, fallback) {
        root.rpc(sockMain, "sessions.messages", {
            "session_id": sessionId
        }, function (mresult, merr) {
            if (token !== root.loadToken)
                return;
            if (merr || !Array.isArray(mresult)) {
                if (fallback)
                    root.pickSession(bookId, fallback.ordered, fallback.idx + 1, token);
                else
                    root.listSessions(bookId, token);
                return;
            }
            if (mresult.length === 0 && fallback) {
                root.pickSession(bookId, fallback.ordered, fallback.idx + 1, token);
                return;
            }
            root.applySession(bookId, sessionId, mresult, token);
        });
    }

    function applySession(bookId, sessionId, rows, token) {
        if (token !== root.loadToken)
            return;
        root.chatBusy = false;
        root.sessionId = sessionId;
        if (sessionId > 0) {
            root.sessionsByBook[bookId] = sessionId;
            root.saveState();
        }
        var loaded = [];
        for (var i = 0; i < rows.length; i++) {
            var m = rows[i];
            if (m.role === "user")
                loaded.push({
                    "kind": "user",
                    "body": String(m.body || "")
                });
            else if (m.role === "assistant")
                loaded.push({
                    "kind": "history",
                    "body": String(m.body || ""),
                    "citations": m.citations || [],
                    "level": m.level !== undefined && m.level !== null ? m.level : -1
                });
        }
        var hl = {};
        for (var hi2 = loaded.length - 1; hi2 >= 0; hi2--) {
            var cites = loaded[hi2].citations || [];
            if (loaded[hi2].kind === "history" && cites.length > 0) {
                for (var ci = 0; ci < cites.length; ci++)
                    hl[cites[ci].chunk_id] = true;
                break;
            }
        }
        root.messages = loaded;
        root.messagesByBook[bookId] = loaded;
        root.highlightChunks = hl;
        root.highlightsByBook[bookId] = hl;
        root.pendingCheckpoint = false;
        root.lastLevel = -1;
        root.lastQuestion = "";
        if (loaded.length > 0) {
            var last = loaded[loaded.length - 1];
            if (last.kind === "history" && last.level >= 0 && last.level < 5)
                root.pendingCheckpoint = true;
            for (var j = loaded.length - 1; j >= 0; j--) {
                if (loaded[j].kind === "history") {
                    root.lastLevel = loaded[j].level;
                    break;
                }
            }
            for (var k = loaded.length - 1; k >= 0; k--) {
                if (loaded[k].kind === "user") {
                    root.lastQuestion = loaded[k].body;
                    break;
                }
            }
        }
        if (root.activeBook && root.activeBook.id === bookId)
            root.refreshPreviewText();
        root.scrollSoon();
    }

    function newSession() {
        if (!root.activeBook || root.asking)
            return;
        root.rpc(sockMain, "sessions.new", {
            "book_id": root.activeBook.id,
            "title": ""
        }, function (result, err) {
            if (err || !result) {
                root.setStatus("new chat: " + (err || "failed"), true);
                return;
            }
            root.sessionId = result.session_id;
            root.sessionsByBook[root.activeBook.id] = result.session_id;
            root.saveState();
            root.messages = [];
            root.messagesByBook[root.activeBook.id] = [];
            root.highlightChunks = {};
            root.highlightsByBook[root.activeBook.id] = {};
            root.pendingCheckpoint = false;
            root.lastLevel = -1;
        });
    }

    function switchBook(bookId) {
        if (root.pendingBookId === bookId)
            return;
        if (!root.activeBook || root.activeBook.id !== bookId)
            root.loadBook(bookId);
    }

    // ---- cursor & preview ----

    function setCursor(ord) {
        if (!root.activeBook)
            return;
        var clamped = Math.max(root.minOrd(), Math.min(ord, root.maxOrd()));
        root.rpc(sockMain, "cursor.set", {
            "book_id": root.activeBook.id,
            "ord": clamped
        }, function (result, err) {
            if (err) {
                root.setStatus("cursor: " + err, true);
                return;
            }
            if (result) {
                root.cursorOrd = result.ord;
                root.cursorLabel = String(result.label);
            }
            root.previewOrd = clamped;
            root.renderPreview();
        });
    }

    function jumpToLabel(label, quote) {
        var ord = root.ordForLabel(label);
        if (label)
            root.focusQuoteLabel = root.citationLabel(label);
        if (quote)
            root.focusQuote = String(quote);
        if (ord > 0) {
            root.previewOrd = ord;
            root.renderPreview();
        }
    }

    function previewCachePath(ord) {
        return root.pagesCacheDir + "/b" + (root.activeBook ? root.activeBook.id : 0) + "-p" + ord + "-120.png";
    }

    function thumbCellW() {
        return root.isPdfBook() ? 30 : 62;
    }

    // `PART I · III · 2` is too long for a filmstrip cell. Keep the
    // deepest two segments (`III · 2`), which still tells the reader
    // where in the book the page sits.
    function shortPageLabel(label) {
        var parts = String(label || "").split(" · ");
        if (parts.length > 2)
            parts = parts.slice(-2);
        return parts.join(" · ");
    }

    function thumbPath(bookId, ord) {
        return root.pagesCacheDir + "/thumbs/b" + bookId + "-p" + ord + ".png";
    }

    function darkCachePath(ord) {
        return root.previewCachePath(ord).replace(/\.png$/, "-dark.png");
    }

    function queueThumbWindow() {
        if (!root.activeBook || !root.isPdfBook())
            return;
        var bookId = root.activeBook.id;
        var lo = Math.max(root.minOrd(), root.previewOrd - 7);
        var hi = Math.min(root.maxOrd(), root.previewOrd + 7);
        for (var ord = lo; ord <= hi; ord++) {
            var key = root.bookKey(bookId, ord);
            if (root.thumbsReady[key] || root.thumbsFailed[key])
                continue;
            var queued = false;
            for (var qi = 0; qi < root.thumbQueue.length; qi++) {
                if (root.thumbQueue[qi].book === bookId && root.thumbQueue[qi].ord === ord) {
                    queued = true;
                    break;
                }
            }
            if (!queued && !(root.thumbBusyBook === bookId && root.thumbBusyOrd === ord))
                root.thumbQueue.push({
                    "book": bookId,
                    "ord": ord,
                    "source": root.bookSource
                });
        }
        root.pumpThumbs();
    }

    function pumpThumbs() {
        if (root.thumbBusyOrd >= 0 || root.thumbQueue.length === 0)
            return;
        var job = root.thumbQueue.shift();
        if (!root.activeBook || job.book !== root.activeBook.id) {
            root.thumbQueue = [];
            return;
        }
        root.thumbBusyBook = job.book;
        root.thumbBusyOrd = job.ord;
        var prefix = root.thumbPath(job.book, job.ord).replace(/\.png$/, "");
        thumbProc.command = ["sh", "-c", "pdftoppm -png -r 20 -f \"$1\" -l \"$1\" -singlefile \"$2\" \"$3\"", "sh", String(job.ord), job.source, prefix];
        thumbProc.running = false;
        thumbProc.running = true;
    }

    Process {
        id: thumbProc

        stdout: StdioCollector {}
        onExited: (code, status) => {
            var book = root.thumbBusyBook;
            var ord = root.thumbBusyOrd;
            root.thumbBusyBook = -1;
            root.thumbBusyOrd = -1;
            if (ord >= 0 && book >= 0) {
                var key = root.bookKey(book, ord);
                var copy = Object.assign({}, root.thumbsReady);
                if (code === 0) {
                    copy[key] = true;
                    root.thumbsReady = copy;
                } else {
                    var failed = Object.assign({}, root.thumbsFailed);
                    failed[key] = true;
                    root.thumbsFailed = failed;
                }
            }
            root.pumpThumbs();
        }
    }

    Process {
        id: thumbScanProc

        stdout: StdioCollector {
            onStreamFinished: {
                var ready = Object.assign({}, root.thumbsReady);
                var failed = Object.assign({}, root.thumbsFailed);
                var parts = String(text || "").split("\n");
                for (var i = 0; i < parts.length; i++) {
                    var m = parts[i].match(/b(\d+)-p(\d+)(-dark)?\.png\s*$/);
                    if (!m)
                        continue;
                    var key = m[1] + ":" + m[2];
                    if (m[3]) {
                        // Legacy dark thumbnails are still valid images;
                        // the strip uses the normal render for both modes.
                        ready[key] = true;
                        delete failed[key];
                    } else {
                        ready[key] = true;
                        delete failed[key];
                    }
                }
                root.thumbsReady = ready;
                root.thumbsFailed = failed;
                root.thumbScanBusy = false;
                root.queueThumbWindow();
            }
        }
    }

    function scanThumbs() {
        if (!root.activeBook || !root.isPdfBook() || root.thumbScanBusy)
            return;
        if (root.scannedBooks[root.activeBook.id])
            return;
        var copy = Object.assign({}, root.scannedBooks);
        copy[root.activeBook.id] = true;
        root.scannedBooks = copy;
        root.thumbScanBusy = true;
        thumbScanProc.command = ["ls", root.pagesCacheDir + "/thumbs"];
        thumbScanProc.running = false;
        thumbScanProc.running = true;
    }

    function renderPreview() {
        root.previewFailed = false;
        root.previewReqOrd = root.previewOrd;
        root.queueThumbWindow();
        // EPUB and text mode have no page raster to fetch.
        if (!root.isPdfBook() || root.previewTextMode) {
            root.previewLoading = false;
            root.loadText();
            return;
        }
        root.previewLoading = true;
        if (!root.activeBook || !root.bookSource)
            return;
        previewProbe.path = "file://" + (root.darkReader ? root.darkCachePath(root.previewOrd) : root.previewCachePath(root.previewOrd));
        previewProbe.reload();
    }

    function showPdfPage() {
        if (root.previewReqOrd !== root.previewOrd || !root.activeBook)
            return;
        var path = "file://" + (root.darkReader ? root.darkCachePath(root.previewOrd) : root.previewCachePath(root.previewOrd));
        root.previewSource = path + "?v=" + (root.previewNonce + 1);
        root.previewReady = true;
        root.previewLoading = false;
        root.previewNonce += 1;
    }

    FileView {
        id: previewProbe

        printErrors: false
        watchChanges: false
        onLoaded: {
            if (root.previewReqOrd !== root.previewOrd)
                return;
            root.showPdfPage();
        }
        onLoadFailed: {
            if (root.previewReqOrd !== root.previewOrd || !root.activeBook)
                return;
            var ord = root.previewOrd;
            var prefix = root.previewCachePath(ord).replace(/\.png$/, "");
            renderProc.command = ["sh", "-c", "pdftoppm -png -r 120 -f \"$1\" -l \"$1\" -singlefile \"$2\" \"$3\" && mv -f \"$3.png\" \"$4.png\" && magick \"$4.png\" -negate -brightness-contrast 0,-13 \"$5\"", "sh", String(ord), root.bookSource, prefix + ".tmp", prefix, root.darkCachePath(ord)];
            renderProc.running = false;
            renderProc.running = true;
        }
    }

    Process {
        id: renderProc

        stdout: StdioCollector {}
        onExited: (code, status) => {
            if (root.previewReqOrd !== root.previewOrd)
                return;
            if (code === 0) {
                root.showPdfPage();
            } else {
                root.previewFailed = true;
                root.previewLoading = false;
            }
        }
    }

    Process {
        id: textProc

        stdout: StdioCollector {
            onStreamFinished: {
                var key = root.textProcKey;
                root.textProcKey = "";
                if (!root.isPdfBook() || !root.activeBook)
                    return;
                if (key !== root.bookKey(root.activeBook.id, root.previewOrd))
                    return;
                var value = String(text || "").trim();
                root.previewText = value;
                root.previewTextLoading = false;
                if (key !== "")
                    root.pageTextCache[key] = value;
            }
        }
    }

    // Repaint EPUB/DjVu text from the cached page payload. Highlights and
    // the locked horizon are pure functions of the current session and
    // cursor, so changing either must never refetch the page.
    function refreshPreviewText() {
        if (!root.activeBook || root.isPdfBook())
            return;
        var key = root.bookKey(root.activeBook.id, root.previewOrd);
        var data = root.pageDataCache[key];
        if (data === undefined)
            return;
        root.previewText = root.epubPreviewHtml(data);
        root.previewTextLoading = false;
    }

    function loadText() {
        if (!root.activeBook)
            return;
        var format = String(root.activeBook.format || "").toLowerCase();
        var ord = root.previewOrd;
        var bookId = root.activeBook.id;
        var key = root.bookKey(bookId, ord);
        root.textReqKey = key;
        if (format === "pdf") {
            if (root.pageTextCache[key] !== undefined) {
                root.previewText = root.pageTextCache[key];
                root.previewTextLoading = false;
                return;
            }
            root.previewTextLoading = true;
            if (!root.bookSource) {
                root.previewText = "";
                root.previewTextLoading = false;
                return;
            }
            textProc.command = ["pdftotext", "-f", String(ord), "-l", String(ord), "-layout", root.bookSource, "-"];
            root.textProcKey = key;
            textProc.running = false;
            textProc.running = true;
        } else {
            var cached = root.pageDataCache[key];
            if (cached !== undefined) {
                root.previewText = root.epubPreviewHtml(cached);
                root.previewTextLoading = false;
                return;
            }
            root.previewTextLoading = true;
            root.rpc(sockMain, "book.page", {
                "book_id": bookId,
                "ord": ord
            }, function (result, err) {
                if (root.textReqKey !== key)
                    return;
                if (err || !result || !result.blocks) {
                    root.previewTextLoading = false;
                    return;
                }
                root.pageDataCache[key] = result;
                if (!root.activeBook || root.activeBook.id !== bookId || root.previewOrd !== ord)
                    return;
                root.previewText = root.epubPreviewHtml(result);
                root.previewTextLoading = false;
            });
        }
    }

    function openInReader() {
        if (!root.bookSource)
            return;
        var path = root.bookSource;
        var isPdf = String(root.activeBook?.format || "").toLowerCase() === "pdf";
        if (isPdf && root.readerIsZathura && root.darkReader) {
            var script = "D=\"$HOME/.cache/quickshell/zathura-dark\"; mkdir -p \"$D\"; : > \"$D/zathurarc\"; [ -f \"$HOME/.config/zathura/zathurarc\" ] && cat \"$HOME/.config/zathura/zathurarc\" >> \"$D/zathurarc\"; printf '%s\\n' 'set recolor true' 'set recolor-keephue true' 'set recolor-dark-color #101010' 'set recolor-light-color #eeeeee' >> \"$D/zathurarc\"; exec zathura -c \"$D\" -P \"$1\" \"$2\"";
            Quickshell.execDetached(["sh", "-c", script, "sh", String(root.previewOrd), path]);
        } else if (isPdf && root.readerIsZathura) {
            Quickshell.execDetached(["zathura", "-P", String(root.previewOrd), path]);
        } else if (isPdf) {
            Quickshell.execDetached(["xdg-open", path + "#page=" + root.previewOrd]);
        } else {
            Quickshell.execDetached(["xdg-open", path]);
        }
    }

    // ---- chat ----

    function appendMessage(msg) {
        root.messages = root.messages.concat([msg]);
        if (root.activeBook)
            root.messagesByBook[root.activeBook.id] = root.messages;
        root.stickBottom = true;
        root.scrollSoon();
    }

    function scrollSoon() {
        scrollTimer.restart();
    }

    Timer {
        id: scrollTimer

        interval: 30
        onTriggered: {
            if (root.activeFlick)
                root.activeFlick.contentY = Math.max(0, root.activeFlick.contentHeight - root.activeFlick.height);
        }
    }

    function maybeWarmForIntent(text) {
        var lower = String(text || "").toLowerCase();
        var needles = ["implement", "code", "how do i", "how to", "show me", "write", "function to", "build"];
        for (var i = 0; i < needles.length; i++) {
            if (lower.includes(needles[i])) {
                root.warm();
                return;
            }
        }
    }

    function sendMessage(question, levelOverride, isDeep) {
        if (!root.activeBook || root.asking || !String(question || "").trim())
            return;
        root.appendMessage({
            "kind": "user",
            "body": question,
            "deep": !!isDeep
        });
        root.lastQuestion = question;
        root.pendingCheckpoint = false;
        root.asking = true;
        root.askStage = "routing";
        root.askTokens = 0;
        root.askStartedAt = Date.now();
        root.askElapsedMs = 0;
        var params = {
            "book_id": root.activeBook.id,
            "message": question,
            "stream": true
        };
        if (root.sessionId > 0)
            params.session_id = root.sessionId;
        if (levelOverride !== null && levelOverride !== undefined && levelOverride >= 0)
            params.level = levelOverride;
        var sent = root.rpc(sockMain, "chat.ask", params, function (result, err) {
            root.asking = false;
            root.askId = 0;
            if (err) {
                root.appendMessage({
                    "kind": "system",
                    "body": "daemon error: " + err,
                    "isError": true
                });
                return;
            }
            if (!result)
                return;
            root.sessionId = result.session_id;
            root.sessionsByBook[root.activeBook.id] = result.session_id;
            root.saveState();
            if (result.level !== undefined)
                root.lastLevel = result.level;
            root.lastIntent = String(result.intent || "");
            if (result.cursor_label)
                root.cursorLabel = String(result.cursor_label);
            var hint = result.hint || {};
            root.pendingCheckpoint = !!hint.checkpoint_question && result.level < 5;
            var hl2 = {};
            var steps2 = hint.steps || [];
            for (var si2 = 0; si2 < steps2.length; si2++) {
                var cites2 = steps2[si2].citations || [];
                for (var cj = 0; cj < cites2.length; cj++)
                    hl2[cites2[cj].chunk_id] = true;
            }
            root.highlightChunks = hl2;
            if (root.activeBook)
                root.highlightsByBook[root.activeBook.id] = hl2;
            root.refreshPreviewText();
            root.appendMessage({
                "kind": "live",
                "hint": hint,
                "level": result.level,
                "intent": result.intent,
                "source": result.source,
                "confidence": result.confidence,
                "abstained": result.abstained,
                "rejected": result.rejected
            });
            root.pollGpu();
        });
        if (sent)
            root.askId = root.nextId - 1;
        else {
            root.asking = false;
            root.appendMessage({
                "kind": "system",
                "body": "not connected to the tutor daemon",
                "isError": true
            });
        }
    }

    function escalate() {
        if (root.asking || root.lastLevel < 0 || root.lastLevel >= 5 || !root.lastQuestion)
            return;
        root.warm();
        root.sendMessage(root.lastQuestion, Math.min(5, root.lastLevel + 1), true);
    }

    function sendComposed() {
        var box = root.activeComposer;
        var typed = box ? box.text.trim() : "";
        var question = typed;
        if (root.pendingSelection) {
            var passage = root.pendingSelection.trim();
            if (!question)
                question = "Explain the passage above.";
            question = "About this passage:\n\"\"\"\n" + passage + "\n\"\"\"\n\n" + question;
            root.pendingSelection = "";
        }
        if (!question)
            return;
        if (box)
            box.text = "";
        root.maybeWarmForIntent(question);
        root.sendMessage(question, null, false);
    }

    function askAboutPreviewPage() {
        var box = root.activeComposer;
        if (!box)
            return;
        var prefix = "About " + root.pageLabel(root.previewOrd) + ": ";
        box.text = box.text.trim() === "" ? prefix : box.text.replace(/\s+$/, "") + "\n" + prefix;
        box.forceActiveFocus();
        box.cursorPosition = box.text.length;
    }

    // ---- selection capture ----

    // Manual capture reports empty/failure; the silent auto-capture on
    // open never touches the status line. Separate processes, no races.
    Process {
        id: selectionProc

        stdout: StdioCollector {
            onStreamFinished: {
                var captured = String(text || "").trim();
                if (captured.length > 2000)
                    captured = captured.slice(0, 2000);
                if (captured.length >= 2)
                    root.pendingSelection = captured;
                else
                    root.setStatus("clipboard empty · copy a passage first, then capture", false);
            }
        }
    }

    Process {
        id: selectionAutoProc

        stdout: StdioCollector {
            onStreamFinished: {
                var captured = String(text || "").trim();
                if (captured.length > 2000)
                    captured = captured.slice(0, 2000);
                if (captured.length >= 2)
                    root.pendingSelection = captured;
            }
        }
    }

    function captureSelection(auto) {
        var proc = auto ? selectionAutoProc : selectionProc;
        proc.command = ["wl-paste", "--type", "text"];
        proc.running = false;
        proc.running = true;
    }

    // ---- ingest ----

    Process {
        id: ingestPickProc

        stdout: StdioCollector {
            onStreamFinished: {
                var picked = String(text || "").trim();
                if (picked)
                    root.startIngest(picked);
            }
        }
    }

    function pickIngestFile() {
        ingestPickProc.command = ["zenity", "--file-selection", "--title", "Ingest a book into the tutor", "--file-filter", "Books | *.pdf *.PDF *.epub *.EPUB *.djvu *.DJVU *.md"];
        ingestPickProc.running = false;
        ingestPickProc.running = true;
    }

    function startIngest(path) {
        var sent = root.rpc(sockMain, "book.ingest", {
            "path": path,
            "stream": true
        }, function (result, err) {
            root.ingestId = 0;
            if (err) {
                root.setStatus("ingest: " + err, true);
                return;
            }
            root.setStatus("", false);
            root.refreshBooks();
            if (result && result.book_id)
                root.loadBook(result.book_id);
        });
        if (sent) {
            root.ingestId = root.nextId - 1;
            root.setStatus("ingesting · extracting…", false);
        } else {
            root.setStatus("not connected · cannot ingest yet", true);
        }
    }

    // ---- IPC ----

    IpcHandler {
        target: "apos_popup"

        function toggle(): void {
            root.focusScreen = Hyprland.focusedMonitor?.name ?? root.focusScreen;
            root.requestToggle();
        }

        function open(): void {
            root.focusScreen = Hyprland.focusedMonitor?.name ?? root.focusScreen;
            root.requestOpen();
        }

        function close(): void {
            root.requestClose();
        }

        function ask(text: string): void {
            if (text && text.trim())
                root.sendMessage(text.trim(), null, false);
        }

        function setCursor(ord: int): void {
            root.setCursor(ord);
        }

        function showPage(label: string, quote: string): void {
            root.jumpToLabel(label, quote || "");
        }

        function escalate(): void {
            root.escalate();
        }

        function toggleText(): void {
            root.previewTextMode = !root.previewTextMode;
            if (root.previewTextMode)
                root.loadText();
        }

        function toggleDark(): void {
            root.darkReader = !root.darkReader;
            root.saveState();
            root.renderPreview();
        }

        function scrollPreview(pct: int): void {
            if (root.activePageScroll && root.activePageScroll.contentItem) {
                var flick = root.activePageScroll.contentItem;
                var maxY = Math.max(0, flick.contentHeight - flick.height);
                flick.contentY = Math.max(0, Math.min(100, pct)) / 100 * maxY;
            }
        }
    }

    Theme {
        id: theme
    }

    Component.onCompleted: {
        mkdirProc.running = true;
        readerProbe.command = ["sh", "-c", "xdg-mime query default application/pdf 2>/dev/null | grep -qi zathura && echo zathura || echo other"];
        readerProbe.running = true;
        root.connectSockets();
    }

    Process {
        id: mkdirProc

        command: ["mkdir", "-p", root.pagesCacheDir, root.pagesCacheDir + "/thumbs"]
    }

    Process {
        id: readerProbe

        stdout: StdioCollector {
            onStreamFinished: root.readerIsZathura = String(text || "").trim() === "zathura"
        }
    }

    Timer {
        id: askClock

        interval: 200
        repeat: true
        running: root.asking
        onTriggered: root.askElapsedMs = Date.now() - root.askStartedAt
    }

    Timer {
        id: previewDebounce

        interval: 180
        onTriggered: root.renderPreview()
    }

    Timer {
        id: openSettle

        interval: 220
        onTriggered: {
            if (!root.open)
                return;
            root.captureSelection(true);
            root.warm();
            root.pollGpu();
        }
    }

    // ---- reusable small controls (square, tonal; no lift, no glow) ----

    // One drawn icon family for the whole drawer. Every mark lives on a
    // 24-unit grid with the same round-cap stroke, so buttons, pager and
    // status rows share a language instead of mixing font glyphs.
    component AposIcon: Canvas {
        id: icon

        required property string name
        property color color: theme.fg_light
        property real strokeWidth: 1.7

        implicitWidth: 14
        implicitHeight: 14
        antialiasing: true

        onNameChanged: requestPaint()
        onColorChanged: requestPaint()
        onStrokeWidthChanged: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()
        Component.onCompleted: requestPaint()

        onPaint: {
            var ctx = getContext("2d");
            ctx.clearRect(0, 0, width, height);
            var s = Math.min(width, height) / 24;
            var ox = (width - 24 * s) / 2;
            var oy = (height - 24 * s) / 2;
            function X(v) {
                return ox + v * s;
            }
            function Y(v) {
                return oy + v * s;
            }
            function line(x1, y1, x2, y2) {
                ctx.beginPath();
                ctx.moveTo(X(x1), Y(y1));
                ctx.lineTo(X(x2), Y(y2));
                ctx.stroke();
            }
            function poly(points, close) {
                ctx.beginPath();
                ctx.moveTo(X(points[0][0]), Y(points[0][1]));
                for (var i = 1; i < points.length; i++)
                    ctx.lineTo(X(points[i][0]), Y(points[i][1]));
                if (close)
                    ctx.closePath();
                ctx.stroke();
            }
            ctx.strokeStyle = icon.color;
            ctx.fillStyle = icon.color;
            ctx.lineWidth = Math.max(1, icon.strokeWidth * s);
            ctx.lineCap = "round";
            ctx.lineJoin = "round";
            switch (icon.name) {
            case "left":
                poly([[15, 4], [7, 12], [15, 20]]);
                break;
            case "right":
                poly([[9, 4], [17, 12], [9, 20]]);
                break;
            case "up":
                poly([[4, 15], [12, 7], [20, 15]]);
                break;
            case "down":
                poly([[4, 9], [12, 17], [20, 9]]);
                break;
            case "external":
                line(7, 17, 17, 7);
                poly([[10, 7], [17, 7], [17, 14]]);
                break;
            case "send":
                poly([[4, 11], [20, 4], [13, 20], [10, 13]], true);
                line(10, 13, 20, 4);
                break;
            case "check":
                poly([[5, 12], [10, 17], [19, 6]]);
                break;
            case "close":
                line(6, 6, 18, 18);
                line(18, 6, 6, 18);
                break;
            case "plus":
                line(12, 5, 12, 19);
                line(5, 12, 19, 12);
                break;
            case "book":
                ctx.beginPath();
                ctx.moveTo(X(4), Y(6));
                ctx.bezierCurveTo(X(7), Y(5), X(10), Y(6), X(12), Y(8));
                ctx.bezierCurveTo(X(14), Y(6), X(17), Y(5), X(20), Y(6));
                ctx.lineTo(X(20), Y(18));
                ctx.bezierCurveTo(X(17), Y(17), X(14), Y(18), X(12), Y(20));
                ctx.bezierCurveTo(X(10), Y(18), X(7), Y(17), X(4), Y(18));
                ctx.closePath();
                ctx.stroke();
                line(12, 8, 12, 20);
                break;
            case "text":
                line(5, 7, 19, 7);
                line(5, 12, 19, 12);
                line(5, 17, 14, 17);
                break;
            case "image":
                ctx.strokeRect(X(4), Y(5), 16 * s, 14 * s);
                ctx.beginPath();
                ctx.arc(X(9), Y(10), 1.4 * s, 0, Math.PI * 2);
                ctx.stroke();
                poly([[5, 17], [9, 13], [12, 16], [15, 13], [19, 16]]);
                break;
            case "doc":
                ctx.strokeRect(X(5), Y(4), 14 * s, 16 * s);
                line(9, 8, 15, 8);
                line(9, 12, 15, 12);
                line(9, 16, 13, 16);
                break;
            case "chat":
                ctx.beginPath();
                ctx.moveTo(X(5), Y(6));
                ctx.lineTo(X(19), Y(6));
                ctx.lineTo(X(19), Y(16));
                ctx.lineTo(X(11), Y(16));
                ctx.lineTo(X(7), Y(19));
                ctx.lineTo(X(7), Y(16));
                ctx.lineTo(X(5), Y(16));
                ctx.closePath();
                ctx.stroke();
                ctx.beginPath();
                ctx.arc(X(9.5), Y(11), 0.9 * s, 0, Math.PI * 2);
                ctx.fill();
                ctx.beginPath();
                ctx.arc(X(14.5), Y(11), 0.9 * s, 0, Math.PI * 2);
                ctx.fill();
                break;
            case "passage":
                poly([[8, 6], [6, 6], [6, 18], [8, 18]]);
                poly([[16, 6], [18, 6], [18, 18], [16, 18]]);
                line(10, 9, 14, 9);
                line(10, 12, 14, 12);
                line(10, 15, 14, 15);
                break;
            case "contrast":
                ctx.beginPath();
                ctx.arc(X(12), Y(12), 7.5 * s, 0, Math.PI * 2);
                ctx.stroke();
                ctx.beginPath();
                ctx.arc(X(12), Y(12), 7.5 * s, -Math.PI / 2, Math.PI / 2);
                ctx.closePath();
                ctx.fill();
                break;
            case "cursor":
                line(12, 5, 12, 19);
                line(9, 5, 15, 5);
                line(9, 19, 15, 19);
                break;
            default:
                ctx.beginPath();
                ctx.arc(X(12), Y(12), 3 * s, 0, Math.PI * 2);
                ctx.stroke();
                break;
            }
        }
    }

    component IconButton: Rectangle {
        id: ibtn

        required property string icon
        property bool enabledState: true
        property bool selected: false
        property bool accentFill: false
        signal clicked

        implicitWidth: 24
        implicitHeight: 22
        radius: 0
        color: !ibtn.enabledState ? "transparent" : (ibtn.accentFill ? (iHover.containsMouse ? Qt.alpha(theme.accent, 0.82) : theme.accent) : (ibtn.selected ? Qt.alpha(theme.accent, 0.16) : (iHover.containsMouse ? Qt.alpha(theme.accent, 0.14) : Qt.alpha(theme.accent, 0.05))))
        border.width: 1
        border.color: !ibtn.enabledState ? Qt.alpha(theme.secondary, 0.25) : Qt.alpha(theme.accent, ibtn.accentFill ? 0.85 : (ibtn.selected ? 0.55 : 0.28))

        AposIcon {
            anchors.centerIn: parent
            name: ibtn.icon
            width: 13
            height: 13
            color: !ibtn.enabledState ? theme.secondary : (ibtn.accentFill ? theme.bg_dark : (ibtn.selected ? theme.accent : theme.fg_light))
        }

        MouseArea {
            id: iHover

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: ibtn.enabledState ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: if (ibtn.enabledState)
                ibtn.clicked()
        }
    }

    component TextButton: Rectangle {
        id: btn

        required property string label
        property bool enabledState: true
        property bool accentFill: false
        property bool plain: false
        property bool selected: false
        property string icon: ""
        property string trailingIcon: ""
        signal clicked

        implicitWidth: btnRow.implicitWidth + (btn.plain ? 10 : 16)
        implicitHeight: 24
        radius: 0
        color: !btn.enabledState ? Qt.alpha(theme.bg_dark, 0.4) : (btn.accentFill ? (btnHover.containsMouse ? Qt.alpha(theme.accent, 0.82) : theme.accent) : (btn.plain ? (btnHover.containsMouse ? Qt.alpha(theme.accent, 0.12) : (btn.selected ? Qt.alpha(theme.accent, 0.1) : "transparent")) : (btnHover.containsMouse ? Qt.alpha(theme.accent, 0.16) : Qt.alpha(theme.accent, 0.07))))
        border.width: 1
        border.color: btn.plain && !btn.selected ? "transparent" : (btn.enabledState ? Qt.alpha(theme.accent, btn.accentFill ? 0.85 : (btn.selected ? 0.55 : 0.35)) : Qt.alpha(theme.secondary, 0.3))

        Behavior on color {
            ColorAnimation {
                duration: 120
            }
        }

        Row {
            id: btnRow

            anchors.centerIn: parent
            spacing: 5

            AposIcon {
                visible: btn.icon !== ""
                name: btn.icon
                width: 12
                height: 12
                anchors.verticalCenter: parent.verticalCenter
                color: btnText.color
            }

            Text {
                id: btnText

                anchors.verticalCenter: parent.verticalCenter
                text: btn.label
                color: !btn.enabledState ? theme.secondary : (btn.accentFill ? theme.bg_dark : ((btn.plain && !btn.selected) ? (btnHover.containsMouse ? theme.accent : theme.fg_light) : theme.accent))
                font.family: root.fontName
                font.pixelSize: 10
                font.bold: btn.accentFill || btn.selected
            }

            AposIcon {
                visible: btn.trailingIcon !== ""
                name: btn.trailingIcon
                width: 11
                height: 11
                anchors.verticalCenter: parent.verticalCenter
                color: btnText.color
            }
        }

        MouseArea {
            id: btnHover

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: btn.enabledState ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: if (btn.enabledState)
                btn.clicked()
        }
    }

    component Chip: Rectangle {
        id: chip

        required property string label
        required property string quote
        signal clicked

        implicitWidth: chipText.implicitWidth + 12
        implicitHeight: 20
        radius: 0
        color: chipHover.containsMouse ? Qt.alpha(theme.accent, 0.2) : Qt.alpha(theme.accent, 0.08)
        border.width: 1
        border.color: Qt.alpha(theme.accent, 0.45)

        Behavior on color {
            ColorAnimation {
                duration: 120
            }
        }

        Text {
            id: chipText

            anchors.centerIn: parent
            text: "[" + root.citationLabel(chip.label) + "]"
            color: theme.accent
            font.family: root.fontName
            font.pixelSize: 10
        }

        MouseArea {
            id: chipHover

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: chip.clicked()
        }
    }

    // ---- windows (one per screen, resident) ----

    Variants {
        id: panels
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win

                required property var modelData
                property bool isClosing: false
                property bool grabReady: false
                readonly property int chatW: 432
                readonly property int previewW: Math.max(400, Math.min(620, Math.round(((modelData?.height || 800) - (theme.floatingMode ? 23 : 4)) * 0.6)))
                readonly property int cardW: previewW + chatW + 4
                readonly property int cardH: Math.max(420, (modelData?.height || 800) - (theme.floatingMode ? 23 : 4))
                property real animX: cardW
                property real animOpacity: 0

                function openPopup() {
                    exitAnim.stop();
                    // Already open: just reclaim focus instead of replaying
                    // the slide (SUPER+N can be hit twice).
                    if (root.open && !isClosing && grabReady) {
                        composer.forceActiveFocus();
                        return;
                    }
                    isClosing = false;
                    root.open = true;
                    animX = cardW;
                    animOpacity = 0;
                    introAnim.restart();
                    root.activeComposer = composer;
                    root.activeFlick = chatFlick;
                    root.activePageScroll = pageScroll;
                    root.gpuState = root.connected ? root.gpuState : "offline";
                    // Clipboard, GPU poll and warm-up are deliberately
                    // deferred until the intro settles: spawning them on
                    // the same frames as the slide is what made the open
                    // stutter.
                    openSettle.restart();
                }

                function closePopup() {
                    if (isClosing || !root.open)
                        return;
                    isClosing = true;
                    grabReady = false;
                    introAnim.stop();
                    exitAnim.start();
                }

                screen: modelData
                // The surface stays mapped (empty mask, no keyboard focus)
                // after the first frame so toggling never waits on a
                // layer-shell map round trip. Content is what animates.
                visible: modelData?.name === root.focusScreen
                color: "transparent"
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: root.open
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top
                WlrLayershell.keyboardFocus: root.open && !win.isClosing ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
                implicitWidth: cardW + 1
                implicitHeight: cardH + 1

                anchors {
                    right: true
                    top: true
                    bottom: true
                }

                margins {
                    right: 2
                    top: theme.floatingMode ? 21 : 2
                    bottom: 2
                }

                mask: Region {
                    item: (root.open || win.isClosing) ? cardViewport : closedMask
                }

                Component.onCompleted: {
                    if (root.open && modelData?.name === root.focusScreen) {
                        openPopup();
                    } else {
                        animX = cardW;
                        animOpacity = 0;
                    }
                }

                onBackingWindowVisibleChanged: {
                    if (backingWindowVisible && root.open) {
                        root.activeComposer = composer;
                        root.activeFlick = chatFlick;
                        root.activePageScroll = pageScroll;
                        composer.forceActiveFocus();
                    }
                }

                Connections {
                    function onRequestOpen() {
                        if (modelData?.name === root.focusScreen)
                            openPopup();
                    }

                    function onRequestClose() {
                        if (modelData?.name === root.focusScreen)
                            closePopup();
                    }

                    function onRequestToggle() {
                        if (modelData?.name !== root.focusScreen)
                            return;
                        if (root.open && !isClosing)
                            closePopup();
                        else
                            openPopup();
                    }

                    target: root
                }

                HyprlandFocusGrab {
                    // Arm only after the intro settles and the surface is
                    // mapped: arming cold makes the grab clear instantly
                    // (focus has not landed yet) and the drawer self-closes.
                    active: root.open && win.grabReady && !win.isClosing
                    windows: [win]
                    onCleared: win.closePopup()
                }

                ParallelAnimation {
                    id: introAnim

                    onFinished: {
                        win.grabReady = true;
                        if (root.open)
                            composer.forceActiveFocus();
                    }

                    NumberAnimation {
                        target: win
                        property: "animX"
                        from: win.cardW
                        to: 0
                        duration: 180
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

                ParallelAnimation {
                    id: pageAnim

                    NumberAnimation {
                        target: pageItem
                        property: "slideX"
                        to: 0
                        duration: 190
                        easing.type: Easing.OutCubic
                    }

                    NumberAnimation {
                        target: pageItem
                        property: "pageOpacity"
                        to: 1
                        duration: 190
                        easing.type: Easing.OutCubic
                    }
                }

                Connections {
                    target: root

                    function onPreviewNonceChanged() {
                        if (!root.previewHeld && root.previewReady) {
                            var dir = root.previewOrd >= root.lastPreviewOrd ? 1 : -1;
                            pageItem.slideX = dir * 26;
                            pageItem.pageOpacity = 0.35;
                            pageAnim.restart();
                        }
                        root.lastPreviewOrd = root.previewOrd;
                    }
                }

                ParallelAnimation {
                    id: exitAnim

                    onStopped: {
                        if (!win.isClosing)
                            return;
                        win.isClosing = false;
                        root.open = false;
                        win.grabReady = false;
                    }

                    NumberAnimation {
                        target: win
                        property: "animX"
                        from: 0
                        to: win.cardW
                        duration: 140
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

                // Zero-size input region used while the drawer is closed:
                // the surface stays mapped for instant opens, but every
                // click passes through to the desktop.
                Item {
                    id: closedMask

                    width: 0
                    height: 0
                }

                Item {
                    id: cardViewport

                    x: 0
                    y: 0
                    width: win.cardW
                    height: win.cardH
                    clip: true

                    Rectangle {
                        id: mainContainer

                        x: win.animX
                        width: parent.width
                        height: parent.height
                        opacity: win.animOpacity
                        color: theme.popupBgColor
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        antialiasing: false
                        focus: true

                        Component.onCompleted: forceActiveFocus()
                        onVisibleChanged: if (visible)
                            forceActiveFocus()

                        Keys.onEscapePressed: win.closePopup()

                        RowLayout {
                            anchors.fill: parent
                            anchors.margins: 1
                            spacing: 0

                            // ---- page preview: left pane, full height ----
                            ColumnLayout {
                                visible: root.previewOpen && root.activeBook !== null
                                Layout.preferredWidth: win.previewW
                                Layout.fillHeight: true
                                spacing: 0

                                // ---- book tabs ----
                                Flickable {
                                    visible: root.activeBook !== null
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 26
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    clip: true
                                    contentWidth: tabsRow.implicitWidth + 4
                                    contentHeight: height
                                    boundsBehavior: Flickable.StopAtBounds

                                    Row {
                                        id: tabsRow

                                        spacing: 4

                                        Repeater {
                                            model: root.books

                                            delegate: Rectangle {
                                                id: tabItem

                                                required property var modelData
                                                required property int index
                                                readonly property bool isActive: (root.pendingBookId || (root.activeBook ? root.activeBook.id : 0)) === modelData.id

                                                implicitWidth: tabText.implicitWidth + 16
                                                implicitHeight: 22
                                                radius: 0
                                                color: tabItem.isActive ? Qt.alpha(theme.accent, 0.14) : (tabHover.containsMouse ? Qt.alpha(theme.accent, 0.08) : "transparent")

                                                Behavior on color {
                                                    ColorAnimation {
                                                        duration: 120
                                                    }
                                                }

                                                Text {
                                                    id: tabText

                                                    anchors.centerIn: parent
                                                    text: " " + root.shortTitle(modelData)
                                                    color: tabItem.isActive ? theme.accent : theme.fg_light
                                                    font.family: root.fontName
                                                    font.pixelSize: 10
                                                    font.bold: tabItem.isActive
                                                    elide: Text.ElideRight
                                                    width: Math.min(implicitWidth, 240)
                                                }

                                                Rectangle {
                                                    visible: tabItem.isActive
                                                    anchors {
                                                        left: parent.left
                                                        right: parent.right
                                                        bottom: parent.bottom
                                                    }
                                                    height: 2
                                                    color: theme.accent
                                                }

                                                MouseArea {
                                                    id: tabHover

                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.switchBook(tabItem.modelData.id)
                                                }
                                            }
                                        }

                                        Text {
                                            visible: root.books.length === 0
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "no books ingested yet"
                                            color: theme.secondary
                                            font.family: root.fontName
                                            font.pixelSize: 10
                                        }
                                    }
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    Layout.leftMargin: 0
                                    Layout.rightMargin: 0
                                    Layout.bottomMargin: 0
                                    color: theme.bg_dark
                                    border.width: 1
                                    border.color: Qt.alpha(theme.accent, 0.25)
                                    radius: 0
                                    clip: true

                                    Item {
                                        id: pageItem

                                        anchors.fill: parent
                                        property real slideX: 0
                                        property real pageOpacity: 1
                                        x: slideX
                                        opacity: pageOpacity

                                        Image {
                                            anchors.fill: parent
                                            source: root.isPdfBook() && !root.previewTextMode && root.previewSource !== "" ? root.previewSource : ""
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true
                                            cache: true
                                            smooth: true
                                            opacity: root.previewLoading ? 0.55 : 1
                                            visible: !root.previewTextMode && root.isPdfBook()

                                            Behavior on opacity {
                                                NumberAnimation {
                                                    duration: 120
                                                }
                                            }
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            width: parent.width - 32
                                            horizontalAlignment: Text.AlignHCenter
                                            text: root.previewFailed ? "page render unavailable" : "rendering page…"
                                            color: theme.secondary
                                            font.family: root.fontName
                                            font.pixelSize: 10
                                            lineHeightMode: Text.ProportionalHeight
                                            lineHeight: 1.4
                                            wrapMode: Text.Wrap
                                            visible: root.isPdfBook() && !root.previewTextMode && root.previewSource === ""
                                        }

                                        Controls.ScrollView {
                                            id: pageScroll
                                            anchors.fill: parent
                                            anchors.margins: 10
                                            visible: root.previewTextMode || !root.isPdfBook()

                                            TextEdit {
                                                id: pageText
                                                width: pageScroll.width

                                                readOnly: true
                                                selectByMouse: true
                                                wrapMode: TextEdit.Wrap
                                                textFormat: String(root.activeBook?.format || "").toLowerCase() === "pdf" ? TextEdit.PlainText : TextEdit.RichText
                                                text: root.previewText
                                                opacity: root.previewTextLoading ? 0.4 : 1
                                                color: theme.fg
                                                selectionColor: theme.accent
                                                selectedTextColor: theme.bg
                                                font.family: String(root.activeBook?.format || "").toLowerCase() === "pdf" ? root.fontName : "Noto Serif"
                                                font.pixelSize: String(root.activeBook?.format || "").toLowerCase() === "pdf" ? 11 : 14

                                                Behavior on opacity {
                                                    NumberAnimation {
                                                        duration: 120
                                                    }
                                                }

                                                Timer {
                                                    id: selTimer

                                                    interval: 350
                                                    onTriggered: {
                                                        var sel = pageText.selectedText.trim();
                                                        if (sel.length >= 2)
                                                            root.pendingSelection = sel.slice(0, 2000);
                                                    }
                                                }

                                                onSelectedTextChanged: selTimer.restart()

                                                onTextChanged: {
                                                    if (pageScroll.contentItem)
                                                        pageScroll.contentItem.contentY = 0;
                                                }
                                            }
                                        }
                                    }
                                }

                                RowLayout {
                                    visible: root.focusQuote !== ""
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    Layout.topMargin: 4
                                    spacing: 6

                                    Text {
                                        text: "[" + root.citationLabel(root.focusQuoteLabel) + "]"
                                        color: theme.accent
                                        font.family: root.fontName
                                        font.pixelSize: 10
                                        font.bold: true
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: "\"" + root.focusQuote + "\""
                                        color: theme.fg_light
                                        font.family: root.fontName
                                        font.pixelSize: 10
                                        lineHeightMode: Text.ProportionalHeight
                                        lineHeight: 1.3
                                        wrapMode: Text.Wrap
                                        maximumLineCount: 4
                                        elide: Text.ElideRight
                                    }
                                }

                                // Reader navigation sits on the exact center
                                // line of the preview column; only the arrows
                                // move, the label never shifts them.
                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    Layout.topMargin: 6
                                    spacing: 8

                                    Item {
                                        Layout.fillWidth: true
                                    }

                                    IconButton {
                                        icon: "left"
                                        implicitWidth: 26
                                        implicitHeight: 22
                                        enabledState: root.cursorOrd > root.minOrd()
                                        onClicked: root.setCursor(root.cursorOrd - 1)
                                    }

                                    Column {
                                        Layout.preferredWidth: 250
                                        spacing: 1

                                        Text {
                                            width: parent.width
                                            horizontalAlignment: Text.AlignHCenter
                                            text: root.pageLabel(root.previewOrd)
                                            color: theme.accent
                                            font.family: root.fontName
                                            font.pixelSize: 12
                                            font.bold: true
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                        }

                                        Text {
                                            width: parent.width
                                            horizontalAlignment: Text.AlignHCenter
                                            visible: root.previewOrd !== root.cursorOrd
                                            text: "cursor " + root.citationLabel(root.cursorLabel)
                                            color: theme.secondary
                                            font.family: root.fontName
                                            font.pixelSize: 9
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                        }
                                    }

                                    IconButton {
                                        icon: "right"
                                        implicitWidth: 26
                                        implicitHeight: 22
                                        enabledState: root.cursorOrd < root.maxOrd()
                                        onClicked: root.setCursor(root.cursorOrd + 1)
                                    }

                                    Item {
                                        Layout.fillWidth: true
                                    }
                                }

                                Item {
                                    id: scrubber

                                    Layout.fillWidth: true
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    Layout.preferredHeight: 50

                                    Flickable {
                                        id: thumbFlick

                                        anchors.fill: parent
                                        clip: true
                                        interactive: false
                                        contentWidth: root.anchorsList.length * root.thumbCellW()
                                        contentHeight: height
                                        boundsBehavior: Flickable.StopAtBounds

                                        Row {
                                            y: 3

                                            Repeater {
                                                model: root.anchorsList

                                                delegate: Rectangle {
                                                    id: thumbItem

                                                    required property var modelData
                                                    required property int index
                                                    readonly property bool isPreview: modelData.ord === root.previewOrd
                                                    readonly property bool isCursor: modelData.ord === root.cursorOrd

                                                    width: root.thumbCellW()
                                                    height: 44
                                                    radius: 0
                                                    color: theme.bg_dark
                                                    border.width: isPreview ? 2 : 1
                                                    border.color: isPreview ? theme.fg : (isCursor ? theme.accent : Qt.alpha(theme.accent, 0.18))

                                                    Image {
                                                        anchors.fill: parent
                                                        anchors.margins: 2
                                                        visible: root.isPdfBook()
                                                        source: {
                                                            if (!root.isPdfBook())
                                                                return "";
                                                            var key = root.bookKey(root.activeBook.id, modelData.ord);
                                                            return root.thumbsReady[key] ? "file://" + root.thumbPath(root.activeBook.id, modelData.ord) : "";
                                                        }
                                                        fillMode: Image.PreserveAspectFit
                                                        asynchronous: true
                                                        cache: true
                                                        smooth: true
                                                    }

                                                    Text {
                                                        visible: !root.isPdfBook()
                                                        anchors.centerIn: parent
                                                        width: parent.width - 6
                                                        horizontalAlignment: Text.AlignHCenter
                                                        text: root.shortPageLabel(modelData.label || modelData.ord)
                                                        color: thumbItem.isPreview ? theme.fg : (thumbItem.isCursor ? theme.accent : theme.fg_light)
                                                        font.family: root.fontName
                                                        font.pixelSize: 8
                                                        font.bold: thumbItem.isCursor
                                                        wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                                                        maximumLineCount: 3
                                                        elide: Text.ElideRight
                                                        lineHeightMode: Text.ProportionalHeight
                                                        lineHeight: 1.05
                                                    }

                                                    Rectangle {
                                                        visible: thumbItem.isCursor
                                                        anchors {
                                                            left: parent.left
                                                            right: parent.right
                                                            bottom: parent.bottom
                                                        }
                                                        height: 3
                                                        color: theme.accent
                                                    }
                                                }
                                            }
                                        }

                                        MouseArea {
                                            id: scrubberMouse

                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            property bool held: false

                                            function ordAtX(x) {
                                                var idx = Math.floor(x / root.thumbCellW());
                                                idx = Math.max(0, Math.min(Math.max(0, root.anchorsList.length - 1), idx));
                                                return root.anchorsList.length ? root.anchorsList[idx].ord : root.previewOrd;
                                            }

                                            onPressed: mouse => {
                                                held = true;
                                                root.previewHeld = true;
                                                root.previewOrd = ordAtX(mouse.x);
                                                previewDebounce.restart();
                                            }

                                            onPositionChanged: mouse => {
                                                if (!held)
                                                    return;
                                                root.previewOrd = ordAtX(mouse.x);
                                                previewDebounce.restart();
                                            }

                                            onReleased: mouse => {
                                                held = false;
                                                root.previewHeld = false;
                                                previewDebounce.stop();
                                                root.setCursor(root.previewOrd);
                                            }
                                        }
                                    }

                                    Connections {
                                        target: root

                                        function recenter() {
                                            if (scrubberMouse.held)
                                                return;
                                            var idx = -1;
                                            for (var i = 0; i < root.anchorsList.length; i++) {
                                                if (root.anchorsList[i].ord === root.previewOrd) {
                                                    idx = i;
                                                    break;
                                                }
                                            }
                                            if (idx < 0)
                                                return;
                                            var maxX = Math.max(0, thumbFlick.contentWidth - thumbFlick.width);
                                            thumbFlick.contentX = Math.max(0, Math.min(maxX, idx * root.thumbCellW() - thumbFlick.width / 2 + root.thumbCellW() / 2));
                                        }

                                        function onPreviewOrdChanged() {
                                            recenter();
                                        }

                                        function onAnchorsListChanged() {
                                            recenter();
                                        }
                                    }
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    Layout.topMargin: 4
                                    Layout.bottomMargin: 8
                                    spacing: 6

                                    TextButton {
                                        visible: root.readerIsZathura
                                        label: "dark"
                                        icon: "contrast"
                                        selected: root.darkReader
                                        plain: true
                                        implicitHeight: 20
                                        onClicked: {
                                            root.darkReader = !root.darkReader;
                                            root.saveState();
                                            root.renderPreview();
                                        }
                                    }

                                    TextButton {
                                        label: "open in reader"
                                        icon: "external"
                                        plain: true
                                        implicitHeight: 20
                                        onClicked: root.openInReader()
                                    }

                                    TextButton {
                                        visible: root.isPdfBook()
                                        label: root.previewTextMode ? "page" : "text"
                                        icon: root.previewTextMode ? "image" : "text"
                                        plain: true
                                        implicitHeight: 20
                                        onClicked: {
                                            root.previewTextMode = !root.previewTextMode;
                                            if (root.previewTextMode)
                                                root.loadText();
                                        }
                                    }

                                    Item {
                                        Layout.fillWidth: true
                                    }

                                    TextButton {
                                        visible: root.previewOrd !== root.cursorOrd
                                        label: "move cursor here"
                                        implicitHeight: 20
                                        accentFill: true
                                        onClicked: root.setCursor(root.previewOrd)
                                    }
                                }
                            }

                            Rectangle {
                                visible: root.previewOpen && root.activeBook !== null
                                Layout.preferredWidth: 1
                                Layout.fillHeight: true
                                color: Qt.alpha(theme.accent, 0.3)
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: 0

                                // ---- active book + cursor scrubber ----
                                // ---- book meta row (controls that remain) ----
                                RowLayout {
                                    visible: root.activeBook !== null
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    Layout.topMargin: 2
                                    spacing: 6

                                    Text {
                                        Layout.fillWidth: true
                                        text: root.activeBook ? (((root.activeBook.author || "") !== "" ? root.activeBook.author + " \u00b7 " : "") + String(root.activeBook.format || "").toUpperCase() + (root.activeBook.domain ? " \u00b7 " + root.activeBook.domain : "")) : ""
                                        color: theme.secondary
                                        font.family: root.fontName
                                        font.pixelSize: 10
                                        elide: Text.ElideRight
                                    }

                                    TextButton {
                                        label: "ingest"
                                        icon: "plus"
                                        plain: true
                                        implicitHeight: 20
                                        enabledState: root.connected && !root.asking && root.ingestId === 0
                                        onClicked: root.pickIngestFile()
                                    }

                                    TextButton {
                                        label: root.previewOpen ? "hide page" : "show page"
                                        icon: root.previewOpen ? "down" : "up"
                                        plain: true
                                        implicitHeight: 20
                                        onClicked: {
                                            root.previewOpen = !root.previewOpen;
                                            root.saveState();
                                            if (root.previewOpen)
                                                root.renderPreview();
                                        }
                                    }

                                    TextButton {
                                        label: "new chat"
                                        icon: "chat"
                                        plain: true
                                        implicitHeight: 20
                                        enabledState: !root.asking
                                        onClicked: root.newSession()
                                    }
                                }

                                // ---- transient status (boot / reconnect / ingest) ----
                                Text {
                                    visible: root.statusLine !== ""
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    Layout.topMargin: 2
                                    text: root.statusLine
                                    color: root.statusIsError ? theme.error : theme.secondary
                                    font.family: root.fontName
                                    font.pixelSize: 10
                                    elide: Text.ElideRight
                                }

                                // ---- chat transcript ----
                                Flickable {
                                    id: chatFlick

                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    Layout.topMargin: 4
                                    clip: true
                                    contentWidth: width
                                    contentHeight: chatColumn.implicitHeight + 8
                                    boundsBehavior: Flickable.StopAtBounds
                                    // A staged switch keeps the previous
                                    // transcript on screen but faded until
                                    // the new session lands.
                                    opacity: root.chatBusy ? 0.45 : 1

                                    Behavior on opacity {
                                        NumberAnimation {
                                            duration: 140
                                        }
                                    }
                                    onContentYChanged: {
                                        root.stickBottom = contentY >= contentHeight - height - 48;
                                    }
                                    onContentHeightChanged: {
                                        if (root.stickBottom)
                                            contentY = Math.max(0, contentHeight - height);
                                    }

                                    Column {
                                        id: chatColumn

                                        width: parent.width
                                        spacing: 0

                                        Repeater {
                                            model: root.messages

                                            delegate: Item {
                                                id: msgItem

                                                required property var modelData
                                                required property int index
                                                readonly property bool isLast: index === root.messages.length - 1
                                                width: chatColumn.width
                                                implicitHeight: msgBody.implicitHeight + 24
                                                property real enterMargin: 10

                                                Component.onCompleted: {
                                                    if (isLast) {
                                                        enterMargin = 18;
                                                        enterAnim.restart();
                                                    }
                                                }

                                                NumberAnimation {
                                                    id: enterAnim

                                                    target: msgItem
                                                    property: "enterMargin"
                                                    to: 10
                                                    duration: 170
                                                    easing.type: Easing.OutCubic
                                                }

                                                Column {
                                                    id: msgBody

                                                    anchors {
                                                        left: parent.left
                                                        right: parent.right
                                                        top: parent.top
                                                        leftMargin: 10
                                                        rightMargin: 10
                                                        topMargin: msgItem.enterMargin
                                                    }
                                                    spacing: 7

                                                    // user turn
                                                    Column {
                                                        visible: msgItem.modelData.kind === "user"
                                                        width: parent.width
                                                        spacing: 3

                                                        Text {
                                                            text: msgItem.modelData.deep ? "DEEPER HINT" : "YOU"
                                                            color: theme.accent
                                                            font.family: root.fontName
                                                            font.pixelSize: 9
                                                            font.bold: true
                                                        }

                                                        Text {
                                                            width: parent.width
                                                            text: String(msgItem.modelData.body || "")
                                                            color: theme.fg
                                                            font.family: root.fontName
                                                            font.pixelSize: 12
                                                            lineHeightMode: Text.ProportionalHeight
                                                            lineHeight: 1.35
                                                            wrapMode: Text.Wrap
                                                        }
                                                    }

                                                    // history turn (rendered text from the ledger)
                                                    Column {
                                                        visible: msgItem.modelData.kind === "history"
                                                        width: parent.width
                                                        spacing: 4

                                                        Text {
                                                            text: "APOS" + (msgItem.modelData.level >= 0 ? " · L" + msgItem.modelData.level + " · " + (root.levelNames[Math.min(msgItem.modelData.level, 5)] || "") : "")
                                                            color: theme.secondary
                                                            font.family: root.fontName
                                                            font.pixelSize: 9
                                                            font.bold: true
                                                        }

                                                        Text {
                                                            width: parent.width
                                                            text: root.mdToHtml(String(msgItem.modelData.body || ""), true)
                                                            textFormat: Text.RichText
                                                            onLinkActivated: link => Qt.openUrlExternally(link)
                                                            color: theme.fg_light
                                                            font.family: root.fontName
                                                            font.pixelSize: 12
                                                            lineHeightMode: Text.ProportionalHeight
                                                            lineHeight: 1.35
                                                            wrapMode: Text.Wrap
                                                        }

                                                        Flow {
                                                            width: parent.width
                                                            spacing: 4
                                                            visible: msgItem.modelData.kind === "history"

                                                            Repeater {
                                                                model: root.historyCitations(String(msgItem.modelData.body || ""))

                                                                delegate: Chip {
                                                                    required property var modelData
                                                                    label: String(modelData.label || "")
                                                                    quote: modelData.quote || ""
                                                                    onClicked: root.jumpToLabel(modelData.label, modelData.quote || "")
                                                                }
                                                            }
                                                        }

                                                        RowLayout {
                                                            visible: msgItem.isLast && msgItem.modelData.level >= 0 && msgItem.modelData.level < 5
                                                            width: parent.width
                                                            spacing: 7

                                                            Item {
                                                                Layout.fillWidth: true
                                                            }

                                                            TextButton {
                                                                label: msgItem.modelData.level >= 4 ? "show full answer" : "deeper hint \u2192 L" + (msgItem.modelData.level + 1)
                                                                implicitHeight: 20
                                                                enabledState: !root.asking
                                                                onClicked: root.escalate()
                                                            }
                                                        }
                                                    }

                                                    // live verified answer
                                                    Column {
                                                        id: liveCol

                                                        visible: msgItem.modelData.kind === "live"
                                                        width: parent.width
                                                        spacing: 5
                                                        property var hint: msgItem.modelData.hint || ({})

                                                        RowLayout {
                                                            width: parent.width
                                                            spacing: 7

                                                            Text {
                                                                text: "L" + msgItem.modelData.level + " · " + (root.levelNames[Math.min(msgItem.modelData.level, 5)] || "")
                                                                color: theme.accent
                                                                font.family: root.fontName
                                                                font.pixelSize: 10
                                                                font.bold: true
                                                            }

                                                            Text {
                                                                text: String(msgItem.modelData.intent || "")
                                                                color: theme.secondary
                                                                font.family: root.fontName
                                                                font.pixelSize: 10
                                                                elide: Text.ElideRight
                                                            }

                                                            Item {
                                                                Layout.fillWidth: true
                                                            }

                                                            Rectangle {
                                                                implicitWidth: srcRow.implicitWidth + 10
                                                                implicitHeight: 18
                                                                radius: 0
                                                                color: Qt.alpha(theme.accent, 0.1)
                                                                border.width: 1
                                                                border.color: Qt.alpha(theme.accent, 0.35)

                                                                Row {
                                                                    id: srcRow

                                                                    anchors.centerIn: parent
                                                                    spacing: 4

                                                                    AposIcon {
                                                                        anchors.verticalCenter: parent.verticalCenter
                                                                        visible: !msgItem.modelData.abstained && String(msgItem.modelData.source || "") === "llm"
                                                                        name: "check"
                                                                        width: 10
                                                                        height: 10
                                                                        color: theme.accent
                                                                    }

                                                                    Text {
                                                                        id: srcText

                                                                        anchors.verticalCenter: parent.verticalCenter
                                                                        text: msgItem.modelData.abstained ? "verbatim · low confidence" : (String(msgItem.modelData.source || "") === "llm" ? "grounded" : String(msgItem.modelData.source || ""))
                                                                        color: theme.accent
                                                                        font.family: root.fontName
                                                                        font.pixelSize: 9
                                                                    }
                                                                }
                                                            }

                                                            Text {
                                                                visible: msgItem.modelData.confidence !== null && msgItem.modelData.confidence !== undefined
                                                                text: msgItem.modelData.confidence !== null && msgItem.modelData.confidence !== undefined ? Math.round(Number(msgItem.modelData.confidence) * 100) + "%" : ""
                                                                color: theme.secondary
                                                                font.family: root.fontName
                                                                font.pixelSize: 10
                                                            }
                                                        }

                                                        // locked horizon: signpost to material past the cursor
                                                        Row {
                                                            visible: liveCol.hint.signpost !== null && liveCol.hint.signpost !== undefined && String(liveCol.hint.signpost).trim() !== ""
                                                            width: parent.width
                                                            spacing: 7

                                                            Rectangle {
                                                                width: 6
                                                                height: 6
                                                                radius: 0
                                                                y: 4
                                                                color: theme.tertiary
                                                            }

                                                            Text {
                                                                width: parent.width - 13
                                                                text: "Beyond your page: " + root.mdToHtml(String(liveCol.hint.signpost || ""), false)
                                                                textFormat: Text.RichText
                                                                onLinkActivated: link => Qt.openUrlExternally(link)
                                                                color: theme.fg_light
                                                                font.family: root.fontName
                                                                font.pixelSize: 10
                                                                lineHeightMode: Text.ProportionalHeight
                                                                lineHeight: 1.3
                                                                wrapMode: Text.Wrap
                                                            }
                                                        }

                                                        Text {
                                                            visible: !liveCol.hint.steps || liveCol.hint.steps.length === 0
                                                            width: parent.width
                                                            text: "Nothing readable matches yet. Move the cursor further into the book, or ask about pages you have already read."
                                                            color: theme.secondary
                                                            font.family: root.fontName
                                                            font.pixelSize: 11
                                                            lineHeightMode: Text.ProportionalHeight
                                                            lineHeight: 1.35
                                                            wrapMode: Text.Wrap
                                                        }

                                                        Repeater {
                                                            model: liveCol.hint.steps || []

                                                            delegate: Column {
                                                                required property var modelData
                                                                required property int index
                                                                width: parent.width
                                                                spacing: 3

                                                                Row {
                                                                    width: parent.width
                                                                    spacing: 7

                                                                    Text {
                                                                        text: (index + 1) + "."
                                                                        color: theme.accent
                                                                        font.family: root.fontName
                                                                        font.pixelSize: 12
                                                                        font.bold: true
                                                                    }

                                                                    Text {
                                                                        width: parent.width - 24
                                                                        text: root.mdToHtml(String(modelData.text || ""), false)
                                                                        textFormat: Text.RichText
                                                                        onLinkActivated: link => Qt.openUrlExternally(link)
                                                                        color: theme.fg
                                                                        font.family: root.fontName
                                                                        font.pixelSize: 12
                                                                        lineHeightMode: Text.ProportionalHeight
                                                                        lineHeight: 1.35
                                                                        wrapMode: Text.Wrap
                                                                    }
                                                                }

                                                                Flow {
                                                                    x: 24
                                                                    width: parent.width - 24
                                                                    spacing: 4

                                                                    Repeater {
                                                                        model: modelData.citations || []

                                                                        delegate: Chip {
                                                                            required property var modelData
                                                                            label: String(modelData.label || "")
                                                                            quote: modelData.quote || ""
                                                                            onClicked: root.jumpToLabel(modelData.label, modelData.quote || "")
                                                                        }
                                                                    }
                                                                }
                                                            }
                                                        }

                                                        // checkpoint question card
                                                        Rectangle {
                                                            visible: liveCol.hint.checkpoint_question !== null && liveCol.hint.checkpoint_question !== undefined && String(liveCol.hint.checkpoint_question).trim() !== "" && msgItem.modelData.level < 5
                                                            width: parent.width
                                                            implicitHeight: checkpointCol.implicitHeight + 16
                                                            radius: 0
                                                            color: Qt.alpha(theme.accent, 0.07)
                                                            border.width: 1
                                                            border.color: Qt.alpha(theme.accent, 0.3)

                                                            Column {
                                                                id: checkpointCol

                                                                anchors {
                                                                    left: parent.left
                                                                    right: parent.right
                                                                    top: parent.top
                                                                    margins: 8
                                                                }
                                                                spacing: 3

                                                                Text {
                                                                    text: "Check yourself"
                                                                    color: theme.accent
                                                                    font.family: root.fontName
                                                                    font.pixelSize: 10
                                                                    font.bold: true
                                                                }

                                                                Text {
                                                                    width: parent.width
                                                                    text: root.mdToHtml(String(liveCol.hint.checkpoint_question || ""), false)
                                                                    textFormat: Text.RichText
                                                                    onLinkActivated: link => Qt.openUrlExternally(link)
                                                                    color: theme.fg
                                                                    font.family: root.fontName
                                                                    font.pixelSize: 12
                                                                    lineHeightMode: Text.ProportionalHeight
                                                                    lineHeight: 1.35
                                                                    wrapMode: Text.Wrap
                                                                }
                                                            }
                                                        }

                                                        // grounding footer: dropped steps + escalation
                                                        RowLayout {
                                                            width: parent.width
                                                            spacing: 7

                                                            Text {
                                                                visible: (msgItem.modelData.rejected || []).length > 0
                                                                Layout.maximumWidth: parent.width * 0.62
                                                                text: msgItem.modelData.rejected && root.rejectedOpenFor === msgItem.index ? msgItem.modelData.rejected.join(" · ") : (msgItem.modelData.rejected && msgItem.modelData.rejected.length > 0 ? msgItem.modelData.rejected.length + " unverified step" + (msgItem.modelData.rejected.length > 1 ? "s" : "") + " dropped · click" : "")
                                                                color: theme.error
                                                                font.family: root.fontName
                                                                font.pixelSize: 10
                                                                wrapMode: Text.Wrap
                                                                maximumLineCount: root.rejectedOpenFor === msgItem.index ? 6 : 1
                                                                elide: Text.ElideRight

                                                                MouseArea {
                                                                    anchors.fill: parent
                                                                    cursorShape: Qt.PointingHandCursor
                                                                    onClicked: root.rejectedOpenFor = root.rejectedOpenFor === msgItem.index ? -1 : msgItem.index
                                                                }
                                                            }

                                                            Item {
                                                                Layout.fillWidth: true
                                                            }

                                                            TextButton {
                                                                visible: msgItem.isLast && msgItem.modelData.level >= 0 && msgItem.modelData.level < 5
                                                                label: msgItem.modelData.level >= 4 ? "show full answer" : "deeper hint · L" + (msgItem.modelData.level + 1)
                                                                trailingIcon: msgItem.modelData.level >= 4 ? "" : "up"
                                                                implicitHeight: 20
                                                                enabledState: !root.asking
                                                                onClicked: root.escalate()
                                                            }
                                                        }
                                                    }

                                                    // system / error row
                                                    Text {
                                                        visible: msgItem.modelData.kind === "system"
                                                        width: parent.width
                                                        text: String(msgItem.modelData.body || "")
                                                        color: msgItem.modelData.isError ? theme.error : theme.secondary
                                                        font.family: root.fontName
                                                        font.pixelSize: 11
                                                        lineHeightMode: Text.ProportionalHeight
                                                        lineHeight: 1.35
                                                        wrapMode: Text.Wrap
                                                    }
                                                }

                                                Rectangle {
                                                    anchors {
                                                        left: parent.left
                                                        right: parent.right
                                                        bottom: parent.bottom
                                                    }
                                                    height: 1
                                                    color: Qt.alpha(theme.accent, 0.08)
                                                }
                                            }
                                        }

                                        // streaming placeholder: phases only, tokens never rendered
                                        Item {
                                            visible: root.asking
                                            width: chatColumn.width
                                            implicitHeight: streamCol.implicitHeight + 12

                                            Column {
                                                id: streamCol

                                                anchors {
                                                    left: parent.left
                                                    right: parent.right
                                                    top: parent.top
                                                    margins: 10
                                                }
                                                spacing: 5

                                                RowLayout {
                                                    width: parent.width
                                                    spacing: 7

                                                    Text {
                                                        text: (root.stageLabels[root.askStage] || "Thinking") + (root.askStage === "generating" ? " L" + root.askLevel : "") + "…"
                                                        color: theme.accent
                                                        font.family: root.fontName
                                                        font.pixelSize: 10
                                                        font.bold: true
                                                    }

                                                    Row {
                                                        spacing: 3

                                                        Repeater {
                                                            model: root.stageOrder

                                                            delegate: Rectangle {
                                                                required property var modelData
                                                                required property int index
                                                                width: 8
                                                                height: 8
                                                                radius: 0
                                                                color: root.stageIndex(root.askStage) >= index ? theme.accent : Qt.alpha(theme.accent, 0.25)
                                                            }
                                                        }
                                                    }

                                                    Item {
                                                        Layout.fillWidth: true
                                                    }

                                                    Text {
                                                        text: (root.askElapsedMs / 1000).toFixed(1) + "s"
                                                        color: theme.secondary
                                                        font.family: root.fontName
                                                        font.pixelSize: 10
                                                    }
                                                }

                                                Text {
                                                    visible: root.askTokens > 0
                                                    width: parent.width
                                                    text: root.askTokens + " chars streamed · unverified until checks pass"
                                                    color: theme.fg_light
                                                    font.family: root.fontName
                                                    font.pixelSize: 10
                                                }
                                            }
                                        }

                                        // empty state
                                        Item {
                                            visible: root.messages.length === 0 && !root.asking && root.activeBook !== null
                                            width: chatColumn.width
                                            implicitHeight: emptyCol.implicitHeight + 24

                                            Column {
                                                id: emptyCol

                                                anchors.centerIn: parent
                                                width: 300
                                                spacing: 10

                                                Text {
                                                    width: parent.width
                                                    horizontalAlignment: Text.AlignHCenter
                                                    text: ""
                                                    color: theme.accent
                                                    opacity: 0.85
                                                    font.family: root.fontName
                                                    font.pixelSize: 20
                                                }

                                                Text {
                                                    width: parent.width
                                                    horizontalAlignment: Text.AlignHCenter
                                                    text: "Ask the book anything"
                                                    color: theme.fg
                                                    font.family: root.fontName
                                                    font.pixelSize: 13
                                                    font.bold: true
                                                }

                                                Text {
                                                    width: parent.width
                                                    horizontalAlignment: Text.AlignHCenter
                                                    text: "Answers stay inside pages you have read, every step cited. Click a citation and the page preview jumps to it."
                                                    color: theme.fg_light
                                                    font.family: root.fontName
                                                    font.pixelSize: 11
                                                    lineHeightMode: Text.ProportionalHeight
                                                    lineHeight: 1.35
                                                    wrapMode: Text.Wrap
                                                }
                                            }
                                        }
                                    }
                                }

                                // ---- captured passage chip ----
                                Rectangle {
                                    visible: root.pendingSelection !== ""
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    Layout.topMargin: 2
                                    implicitHeight: 24
                                    radius: 0
                                    color: Qt.alpha(theme.accent, 0.08)
                                    border.width: 1
                                    border.color: Qt.alpha(theme.accent, 0.35)

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: 8
                                        anchors.rightMargin: 4
                                        spacing: 7

                                        Text {
                                            text: "passage"
                                            color: theme.accent
                                            font.family: root.fontName
                                            font.pixelSize: 9
                                            font.bold: true
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: root.pendingSelection.replace(/\s+/g, " ")
                                            color: theme.fg_light
                                            font.family: root.fontName
                                            font.pixelSize: 10
                                            elide: Text.ElideRight
                                        }

                                        Item {
                                            implicitWidth: 18
                                            implicitHeight: 18

                                            AposIcon {
                                                anchors.centerIn: parent
                                                name: "close"
                                                width: 11
                                                height: 11
                                                color: theme.fg_light
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.pendingSelection = ""
                                            }
                                        }
                                    }
                                }

                                // ---- composer ----
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    Layout.leftMargin: 8
                                    Layout.rightMargin: 8
                                    Layout.topMargin: 4
                                    Layout.bottomMargin: 8
                                    spacing: 5

                                    Controls.ScrollView {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 54

                                        Controls.TextArea {
                                            id: composer

                                            enabled: root.activeBook !== null
                                            selectByMouse: true
                                            wrapMode: TextEdit.Wrap
                                            textFormat: TextEdit.PlainText
                                            placeholderText: root.pendingCheckpoint ? "Answer the checkpoint above…" : "Ask about the book…"
                                            placeholderTextColor: Qt.alpha(theme.fg, 0.5)
                                            color: theme.fg
                                            selectionColor: theme.accent
                                            selectedTextColor: theme.bg
                                            font.family: root.fontName
                                            font.pixelSize: 12
                                            leftPadding: 8
                                            rightPadding: 8
                                            topPadding: 6
                                            bottomPadding: 6

                                            background: Rectangle {
                                                color: Qt.alpha(theme.accent, composer.activeFocus ? 0.085 : 0.025)
                                                border.width: 1
                                                border.color: Qt.alpha(theme.accent, composer.activeFocus ? 0.75 : 0.3)
                                                radius: 0

                                                Behavior on border.color {
                                                    ColorAnimation {
                                                        duration: 120
                                                    }
                                                }
                                            }

                                            onTextChanged: root.maybeWarmForIntent(text)

                                            Keys.onReturnPressed: event => {
                                                if (!(event.modifiers & Qt.ShiftModifier)) {
                                                    root.sendComposed();
                                                    event.accepted = true;
                                                }
                                            }
                                            Keys.onEnterPressed: event => {
                                                if (!(event.modifiers & Qt.ShiftModifier)) {
                                                    root.sendComposed();
                                                    event.accepted = true;
                                                }
                                            }
                                            Keys.onEscapePressed: {
                                                if (root.pendingSelection !== "")
                                                    root.pendingSelection = "";
                                                else
                                                    win.closePopup();
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 7

                                        TextButton {
                                            label: "ask about highlighted passage"
                                            icon: "passage"
                                            plain: true
                                            implicitHeight: 24
                                            enabledState: !root.asking
                                            onClicked: {
                                                root.captureSelection(false);
                                                composer.forceActiveFocus();
                                            }
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                        }

                                        TextButton {
                                            label: root.asking ? "asking…" : "Ask"
                                            trailingIcon: root.asking ? "" : "send"
                                            implicitWidth: 74
                                            implicitHeight: 24
                                            accentFill: true
                                            enabledState: !root.asking && root.activeBook !== null && (composer.text.trim() !== "" || root.pendingSelection !== "")
                                            onClicked: root.sendComposed()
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

    function stageIndex(stage) {
        var i = root.stageOrder.indexOf(stage);
        return i < 0 ? 0 : i;
    }

    function mixHex(c1, c2, t) {
        function h(v) {
            var s = Math.round(v * 255).toString(16);
            return s.length < 2 ? "0" + s : s;
        }
        return "#" + h(c1.r + (c2.r - c1.r) * t) + h(c1.g + (c2.g - c1.g) * t) + h(c1.b + (c2.b - c1.b) * t);
    }

    // EPUB/DjVu preview as rich text: blocks cited by the latest answer
    // are highlighted, blocks past the cursor are dimmed as locked
    // horizon. This mirrors what the backend may actually send.
    function epubPreviewHtml(result) {
        var blocks = result.blocks || [];
        var fgHex = root.hexColor(theme.fg);
        var dimHex = root.hexColor(theme.fg_light);
        var secondaryHex = root.hexColor(theme.secondary);
        var hiBg = root.mixHex(theme.bg, theme.accent, 0.18);
        var parts = [];
        var lastHeading = null;
        var anyReadable = false;
        var anyLocked = false;
        for (var i = 0; i < blocks.length; i++) {
            var b = blocks[i];
            var locked = b.ord_end !== undefined && b.ord_end !== null && b.ord_end > root.cursorOrd;
            if (locked)
                anyLocked = true;
            else
                anyReadable = true;
            var heading = String(b.heading_path || "");
            if (heading && heading !== lastHeading) {
                lastHeading = heading;
                parts.push('<b><font color="' + (locked ? dimHex : fgHex) + '">' + heading.replace(/&/g, "&amp;").replace(/</g, "&lt;") + "</font></b>");
            }
            var text = String(b.text || "").replace(/([^\n])\n(?!\n)/g, "$1 ").replace(/\n{3,}/g, "\n\n").trim();
            text = text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
            var cited = !locked && root.highlightChunks[b.chunk_id];
            if (cited)
                parts.push('<span style="background-color:' + hiBg + '"><font color="' + fgHex + '">' + text + "</font></span>");
            else
                parts.push('<font color="' + (locked ? dimHex : fgHex) + '">' + text + "</font>");
        }
        var banner = "";
        if (anyLocked && !anyReadable)
            banner = '<font color="' + secondaryHex + '"><i>Beyond your page: the tutor only receives this section as a signpost until your cursor reaches it.</i></font><br/><br/>';
        return banner + parts.join("<br/><br/>");
    }

    function hexColor(c) {
        function h(v) {
            var s = Math.round(v * 255).toString(16);
            return s.length < 2 ? "0" + s : s;
        }
        return "#" + h(c.r) + h(c.g) + h(c.b);
    }

    // Minimal markdown subset -> Qt rich text: bold, italic, code (accent),
    // links, headings, bullets, > quotes; history citation lines and
    // Check yourself / Signpost prefixes get tonal treatments.
    function mdToHtml(md, isHistory) {
        var accentHex = root.hexColor(theme.accent);
        var secondaryHex = root.hexColor(theme.secondary);
        var outLines = [];
        var rawLines = String(md || "").split("\n");
        for (var li = 0; li < rawLines.length; li++) {
            var line = rawLines[li].replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
            var trimmed = line.trim();
            if (isHistory && /^\s*\[[^\]]*·\s*"/.test(trimmed)) {
                if (!root.isPdfBook())
                    line = line.replace(/^(\s*)\[p\.\s+/i, "$1[");
                outLines.push('<font color="' + secondaryHex + '">' + line + "</font>");
                continue;
            }
            if (trimmed.startsWith("&gt;")) {
                outLines.push("<i>" + trimmed.slice(4).trim() + "</i>");
                continue;
            }
            var hm = trimmed.match(/^#{1,3}\s+(.*)$/);
            if (hm) {
                outLines.push("<b>" + hm[1] + "</b>");
                continue;
            }
            if (trimmed.startsWith("- ") || trimmed.startsWith("* "))
                line = line.replace(/^(\s*)- /, "$1\u2022 ").replace(/^(\s*)\* /, "$1\u2022 ");
            if (isHistory && trimmed.startsWith("Check yourself:"))
                line = line.replace("Check yourself:", "<b>Check yourself:</b>");
            if (isHistory && trimmed.startsWith("Signpost:"))
                line = "<i>" + line + "</i>";
            var codes = [];
            line = line.replace(/`([^`]+)`/g, function (m, c) {
                codes.push(c);
                return "\uE000" + (codes.length - 1) + "\uE001";
            });
            line = line.replace(/\[([^\]]+)\]\((https?:[^)\s]+)\)/g, '<a href="$2">$1</a>');
            line = line.replace(/\*\*([^*]+)\*\*/g, "<b>$1</b>");
            line = line.replace(/(^|[^*])\*([^*\n]+)\*/g, "$1<i>$2</i>");
            line = line.replace(/(^|[^_\w])_([^_\n]+)_/g, "$1<i>$2</i>");
            line = line.replace(/\uE000(\d+)\uE001/g, function (m, idx) {
                return '<font color="' + accentHex + '">' + codes[parseInt(idx)] + "</font>";
            });
            outLines.push(line);
        }
        return outLines.join("<br/>");
    }

    function historyCitations(body) {
        var out = [];
        var re = /\[(.+?)\s*·\s*"([^"]*)"\]/g;
        var m;
        var guard = 0;
        while ((m = re.exec(body)) !== null && guard++ < 24) {
            out.push({
                "label": m[1].trim(),
                "quote": m[2] || ""
            });
        }
        return out;
    }
}
