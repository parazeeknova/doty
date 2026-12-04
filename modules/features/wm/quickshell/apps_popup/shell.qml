import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "bar_attachment" as Bar

Scope {
    id: root

    property string homeDir: Quickshell.env("HOME")
    property var apps: []
    property var mostUsed: []
    property var webHistory: []
    property var fileHistory: []
    property var filteredApps: []
    property var activeWindows: []
    property int selectedActiveWindowIndex: -1
    property var gitRepos: []
    property var bookmarks: []
    property var fileResults: []
    property string fileResultsQuery: ""
    property string fileSearchError: ""
    readonly property string fileQuery: {
        const query = rawSearchQuery.trim();
        if (effectiveScope === "files")
            return query.startsWith("@") ? query.substring(1).trim() : query;
        return effectiveScope === "root" && query.length >= 2 ? query : "";
    }
    onFileQueryChanged: {
        fileSearchError = "";
        fileSearchDebounce.stop();
        if (fileQuery && fileResultsQuery !== fileQuery)
            fileSearchDebounce.start();
    }
    property var displayList: []
    property bool isLoaded: false
    property string activeScope: Quickshell.env("QS_START_SCOPE") || "root"
    property bool directScopeMode: Quickshell.env("QS_START_SCOPE") !== ""
    readonly property string effectiveScope: {
        if (root.activeScope !== "root")
            return root.activeScope;
        var q = root.searchQuery.trim();
        if (q.startsWith("!"))
            return "web";
        if (q.startsWith("@"))
            return "files";
        if (q.startsWith("#"))
            return "github";
        if (q.startsWith("~"))
            return "bookmarks";
        return "root";
    }
    readonly property bool isWebSearchMode: effectiveScope === "web"
    readonly property bool isFileSearchMode: effectiveScope === "files"
    readonly property bool isGitRepoMode: effectiveScope === "github"
    onIsGitRepoModeChanged: {
        if (isGitRepoMode && gitRepos.length === 0 && !gitRepoListProc.running) {
            gitRepoListProc.running = true;
        }
    }
    readonly property bool isBookmarkMode: effectiveScope === "bookmarks"
    property string searchQuery: ""
    property int selectedIndex: 0
    property string rawSearchQuery: ""
    readonly property string fontName: "FiraCode Nerd Font"
    readonly property color mutedAccent: Qt.alpha(theme.accent, 0.68)
    property var pendingCommand: null
    property var actionCatalog: []
    property bool recording: false
    property var actionStatus: ({})
    readonly property string wabiPath: "PATH=" + homeDir + "/.local/bin:" + Quickshell.env("PATH")
    readonly property var wabiDesktop: ["env", wabiPath, "wabi-desktop"]
    readonly property bool launcherMapped: launcherWindows.instances.some(window => window.backingWindowVisible)
    onLauncherMappedChanged: {
        if (launcherMapped) {
            fileIndexProc.running = true;
            actionCatalogProc.running = true;
            actionStatusProc.running = true;
            recordingStatusProc.running = true;
        } else {
            launchPendingCommand();
        }
    }
    LauncherActions {
        id: actions

        catalog: root.actionCatalog
        state: {
            const webcam = ToplevelManager.toplevels.values.some(toplevel => toplevel.appId === "wabi-webcam");
            return Object.assign({}, root.actionStatus, {
                recording: root.recording,
                webcam
            });
        }
    }
    readonly property var launcherActions: actions.items
    readonly property var scopeAction: actions.findScope(launcherActions, effectiveScope)
    readonly property bool isActionMenu: !!scopeAction?.children
    onLauncherActionsChanged: {
        if (launcherMapped)
            rebuildDisplayList(true);
    }

    function scopeTitle(scope) {
        return actions.findScope(launcherActions, scope)?.label || "Applications";
    }

    function scopePlaceholder() {
        if (effectiveScope === "apps")
            return "search applications...";
        if (effectiveScope === "web")
            return "search the web (!yt, !g, !gh, !w)...";
        if (effectiveScope === "files")
            return "search home files & folders...";
        if (effectiveScope === "github")
            return "search github repos...";
        if (effectiveScope === "bookmarks")
            return "search or type url to bookmark...";
        if (isActionMenu)
            return "search " + scopeAction.label.toLowerCase() + "...";
        return "search apps & actions...";
    }

    function enterScope(scope) {
        root.directScopeMode = false;
        root.activeScope = scope;
        root.searchQuery = "";
        root.rawSearchQuery = "";
        root.selectedActiveWindowIndex = -1;
        root.selectedIndex = 0;
        root.resetSearchInput("");
        root.filterApps();
    }

    function activateLauncherAction(action) {
        if (action.scope) {
            root.enterScope(action.scope);
            return;
        }
        root.pendingCommand = action.id ? root.wabiDesktop.concat(["launcher", "run", action.id, theme.floatingMode ? "floating" : "tiling", Hyprland.focusedMonitor?.name || ""]) : action.command;
        root.requestClose();
        root.launchPendingCommand();
    }

    function launchPendingCommand() {
        if (root.launcherMapped || !root.pendingCommand)
            return;
        const command = root.pendingCommand;
        root.pendingCommand = null;
        Qt.callLater(() => Quickshell.execDetached(command));
    }

    function goBack() {
        if (root.activeScope === "root" || root.directScopeMode)
            return false;
        root.enterScope(actions.parentScope(root.launcherActions, root.activeScope) || "root");
        return true;
    }

    // Warm-open mode: process stays alive after close, reopened via IPC.
    property bool stayResident: true

    signal requestClose
    signal requestOpen
    signal requestToggle
    signal requestToggleScope(string scope)
    signal resetSearchInput(string text)

    function filterApps() {
        var trimmedQuery = searchQuery.trim();
        if (trimmedQuery === "") {
            filteredApps = apps;
        } else {
            var temp = [];
            var query = searchQuery.toLowerCase();
            for (var i = 0; i < apps.length; i++) {
                var app = apps[i];
                if (app.name.toLowerCase().indexOf(query) !== -1 || app.exec.toLowerCase().indexOf(query) !== -1)
                    temp.push(app);
            }
            filteredApps = temp;
            if (root.effectiveScope === "root") {
                if (root.gitRepos.length === 0 && !gitRepoListProc.running)
                    gitRepoListProc.running = true;
            }
        }
        rebuildDisplayList(false);
    }

    function parseWebSearch(query) {
        var q = query.trim();
        if (!q.startsWith("!"))
            return null;

        var firstSpace = q.indexOf(" ");
        var trigger = "";
        var searchText = "";
        if (firstSpace === -1) {
            // No space yet, e.g. "!yt" or "!hello"
            trigger = q.toLowerCase();
            searchText = "";
        } else {
            trigger = q.substring(0, firstSpace).toLowerCase();
            searchText = q.substring(firstSpace + 1).trim();
        }
        var engineName = "duckduckgo";
        var searchUrl = "https://duckduckgo.com/?q=";
        if (trigger === "!yt" || trigger === "!youtube") {
            engineName = "youtube";
            searchUrl = "https://www.youtube.com/results?search_query=";
        } else if (trigger === "!g" || trigger === "!google") {
            engineName = "google";
            searchUrl = "https://www.google.com/search?q=";
        } else if (trigger === "!gh" || trigger === "!github") {
            engineName = "github";
            searchUrl = "https://github.com/search?q=";
        } else if (trigger === "!w" || trigger === "!wiki" || trigger === "!wikipedia") {
            engineName = "wikipedia";
            searchUrl = "https://en.wikipedia.org/wiki/Special:Search?search=";
        } else {
            // Not a registered engine, treat the whole string after "!" as query, or if it has trigger, check
            engineName = "duckduckgo";
            searchUrl = "https://duckduckgo.com/?q=";
            if (firstSpace === -1)
                searchText = q.substring(1);
            else
                searchText = q.substring(1); // e.g. "!hello world" -> query is "hello world"
        }
        return {
            "engine": engineName,
            "url": searchUrl + encodeURIComponent(searchText),
            "query": searchText
        };
    }

    function getTriggerForEngine(engine) {
        if (engine === "youtube")
            return "!yt";

        if (engine === "google")
            return "!g";

        if (engine === "github")
            return "!gh";

        if (engine === "wikipedia")
            return "!w";

        return "!";
    }

    function getReconstructedQuery(item) {
        if (!item || item.type !== "web_search")
            return "";

        if (item.is_history) {
            var trigger = root.getTriggerForEngine(item.engine);
            if (trigger === "!")
                return "!" + item.query;
            else
                return trigger + " " + item.query;
        } else {
            var q = root.rawSearchQuery.trim();
            if (q && !q.startsWith("!"))
                return "!" + q;
            return root.searchQuery;
        }
    }

    function launchWebSearch(query) {
        if (!query)
            return;

        var q = query.trim();
        if (q === "!" || q === "!yt" || q === "!youtube" || q === "!g" || q === "!google" || q === "!gh" || q === "!github" || q === "!w" || q === "!wiki" || q === "!wikipedia")
            return;

        var searchQuery = q.startsWith("!") ? q : "!" + q;
        Quickshell.execDetached([root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--web-search", searchQuery]);
        root.requestClose();
    }

    function launchWebSearchItem(item) {
        if (!item || item.type !== "web_search")
            return;

        root.launchWebSearch(root.getReconstructedQuery(item));
    }

    function launchFile(path, screenName) {
        if (!path)
            return;

        root.pendingCommand = ["env", root.wabiPath, root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--open-file", path, screenName];
        root.requestClose();
        root.launchPendingCommand();
    }

    function launchGitRepo(url) {
        if (!url)
            return;

        Quickshell.execDetached(["hyprctl", "dispatch", "hl.dsp.focus({workspace=1})"]);
        Quickshell.execDetached(["xdg-open", url]);
        root.requestClose();
    }

    function launchBookmark(url) {
        if (!url)
            return;

        Quickshell.execDetached(["hyprctl", "dispatch", "hl.dsp.focus({workspace=1})"]);
        Quickshell.execDetached(["xdg-open", url]);
        root.requestClose();
    }

    function saveBookmark(url) {
        if (!url)
            return;

        var originalUrl = url;
        if (root.rawSearchQuery.trim().startsWith("~")) {
            var inputUrl = root.rawSearchQuery.trim().substring(1).trim();
            if (inputUrl.toLowerCase() === url.toLowerCase())
                originalUrl = inputUrl;
        }
        addBookmarkProc.running = false;
        addBookmarkProc.command = [root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--add-bookmark", originalUrl];
        addBookmarkProc.running = true;
    }

    function deleteBookmark(url) {
        if (!url)
            return;

        deleteBookmarkProc.running = false;
        deleteBookmarkProc.command = [root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--delete-bookmark", url];
        deleteBookmarkProc.running = true;
    }

    function isSelectableItem(item) {
        if (!item)
            return false;
        return item.type === "app" || item.type === "action_mode" || item.type === "web_search" || item.type === "file" || item.type === "git_repo" || item.type === "bookmark" || item.type === "add_bookmark";
    }

    function hasFilePreview(item) {
        return item.type === "file" && /\.(?:png|jpe?g|svgz?|gif|webp|bmp|ico|tiff?|avif|heic|heif|jxl|qoi)$/i.test(item.data?.path || "");
    }

    function filePreviewUrl(path) {
        const absolute = path.startsWith("~/") ? homeDir + path.substring(1) : path;
        return "file://" + absolute.split("/").map(segment => encodeURIComponent(segment)).join("/");
    }

    function resultRowHeight(item) {
        if (hasFilePreview(item))
            return 38;
        if (item.type === "action_mode")
            return 16;
        return item.type === "header" ? 15 : (item.type === "separator" ? 5 : 22);
    }

    function getActiveDisplayList() {
        return root.displayList;
    }

    function rebuildDisplayList(preserveSelection) {
        var prevItem = (preserveSelection && root.displayList[root.selectedIndex]) ? root.displayList[root.selectedIndex] : null;
        var list = [];
        var query = root.searchQuery.trim();
        var scope = root.effectiveScope;

        if (scope === "bookmarks") {
            var bookmarkQuery = query.startsWith("~") ? query.substring(1).trim() : query;
            var matching = [];
            for (var idx = 0; idx < root.bookmarks.length; idx++) {
                var bm = root.bookmarks[idx];
                if (bookmarkQuery === "" || bm.url.toLowerCase().indexOf(bookmarkQuery) !== -1 || bm.name.toLowerCase().indexOf(bookmarkQuery) !== -1)
                    matching.push(bm);
            }
            if (matching.length > 0) {
                list.push({
                    "type": "header",
                    "name": "saved bookmarks"
                });
                for (var i = 0; i < matching.length; i++) {
                    list.push({
                        "type": "bookmark",
                        "data": matching[i]
                    });
                }
            }
            if (bookmarkQuery !== "") {
                var alreadyBookmarked = false;
                for (var i2 = 0; i2 < root.bookmarks.length; i2++) {
                    var normUrl = bookmarkQuery.toLowerCase();
                    if (!normUrl.includes("://"))
                        normUrl = "https://" + normUrl;

                    if (root.bookmarks[i2].url.toLowerCase() === normUrl) {
                        alreadyBookmarked = true;
                        break;
                    }
                }
                if (!alreadyBookmarked)
                    list.unshift({
                        "type": "add_bookmark",
                        "url": bookmarkQuery
                    });
            } else if (matching.length === 0) {
                list.push({
                    "type": "header",
                    "name": "type a URL to bookmark..."
                });
            }
            root.displayList = list;
        } else if (scope === "web") {
            if (query === "" || query === "!") {
                if (root.webHistory.length > 0) {
                    list.push({
                        "type": "header",
                        "name": "recent web searches"
                    });
                    for (var wi = 0; wi < root.webHistory.length; wi++) {
                        var witem = root.webHistory[wi];
                        list.push({
                            "type": "web_search",
                            "engine": witem.engine,
                            "url": witem.url,
                            "query": witem.query,
                            "is_history": true
                        });
                    }
                } else {
                    list.push({
                        "type": "web_search",
                        "engine": "duckduckgo",
                        "url": "",
                        "query": "",
                        "is_history": false
                    });
                }
            } else {
                var webSearch = null;
                if (query.startsWith("!"))
                    webSearch = root.parseWebSearch(root.searchQuery);
                else if (query !== "")
                    webSearch = {
                        "engine": "duckduckgo",
                        "url": "https://duckduckgo.com/?q=" + encodeURIComponent(query),
                        "query": query
                    };
                if (webSearch) {
                    list.push({
                        "type": "web_search",
                        "engine": webSearch.engine,
                        "url": webSearch.url,
                        "query": webSearch.query,
                        "is_history": false
                    });
                } else {
                    var triggerName = query.toLowerCase();
                    var engine = "duckduckgo";
                    if (triggerName === "!yt" || triggerName === "!youtube")
                        engine = "youtube";
                    else if (triggerName === "!g" || triggerName === "!google")
                        engine = "google";
                    else if (triggerName === "!gh" || triggerName === "!github")
                        engine = "github";
                    else if (triggerName === "!w" || triggerName === "!wiki" || triggerName === "!wikipedia")
                        engine = "wikipedia";
                    list.push({
                        "type": "web_search",
                        "engine": engine,
                        "url": "",
                        "query": "",
                        "is_history": false
                    });
                }
            }
            root.displayList = list;
        } else if (scope === "files") {
            if (root.fileQuery === "") {
                if (root.fileHistory.length > 0) {
                    list.push({
                        "type": "header",
                        "name": "recent files"
                    });
                    for (var fi = 0; fi < root.fileHistory.length; fi++) {
                        list.push({
                            "type": "file",
                            "data": root.fileHistory[fi]
                        });
                    }
                } else {
                    list.push({
                        "type": "header",
                        "name": "type to search files..."
                    });
                }
            } else if (root.fileResultsQuery === root.fileQuery && root.fileResults.length > 0) {
                list = root.fileResults.map(file => ({
                            type: "file",
                            data: file
                        }));
            } else {
                const message = root.fileSearchError || (root.fileResultsQuery === root.fileQuery ? "no matching files" : "searching home folder…");
                list.push({
                    type: "header",
                    name: message
                });
            }
            root.displayList = list;
        } else if (scope === "github") {
            var gitQuery = query.startsWith("#") ? query.substring(1).trim() : query;
            if (gitQuery === "") {
                if (root.gitRepos.length > 0) {
                    list.push({
                        "type": "header",
                        "name": "your repos"
                    });
                    for (var gi = 0; gi < root.gitRepos.length; gi++) {
                        list.push({
                            "type": "git_repo",
                            "data": root.gitRepos[gi]
                        });
                    }
                } else {
                    list.push({
                        "type": "header",
                        "name": "type to search repos..."
                    });
                }
                root.displayList = list;
            } else {
                gitRepoSearchDebounce.restart();
            }
        } else if (root.isActionMenu) {
            list = actions.rows(root.scopeAction.children, query);
            root.displayList = list;
        } else if (scope === "apps") {
            if (query === "") {
                if (root.mostUsed.length > 0) {
                    list.push({
                        "type": "header",
                        "name": "most used"
                    });
                    for (var ami = 0; ami < root.mostUsed.length; ami++) {
                        list.push({
                            "type": "app",
                            "data": root.mostUsed[ami]
                        });
                    }
                    list.push({
                        "type": "separator"
                    });
                }
                for (var aj = 0; aj < filteredApps.length; aj++) {
                    list.push({
                        "type": "app",
                        "data": filteredApps[aj]
                    });
                }
            } else {
                for (var ak2 = 0; ak2 < filteredApps.length; ak2++) {
                    list.push({
                        "type": "app",
                        "data": filteredApps[ak2]
                    });
                }
            }
            root.displayList = list;
        } else {
            if (query === "") {
                list = actions.rows(root.launcherActions, "");
            } else {
                const matchedActions = actions.rows(root.launcherActions, query);

                var matchedBookmarks = [];
                for (var bi = 0; bi < root.bookmarks.length; bi++) {
                    var bm = root.bookmarks[bi];
                    if ((bm.url || "").toLowerCase().indexOf(query) !== -1 || (bm.name || "").toLowerCase().indexOf(query) !== -1) {
                        matchedBookmarks.push({
                            "type": "bookmark",
                            "data": bm
                        });
                        if (matchedBookmarks.length >= 5)
                            break;
                    }
                }

                const matchedFiles = root.fileQuery && root.fileResultsQuery === root.fileQuery ? root.fileResults.map(file => ({
                            type: "file",
                            data: file
                        })) : [];

                var matchedRepos = [];
                for (var gri = 0; gri < root.gitRepos.length; gri++) {
                    var repo = root.gitRepos[gri];
                    if ((repo.name || "").toLowerCase().indexOf(query) !== -1 || (repo.owner_login || "").toLowerCase().indexOf(query) !== -1 || (repo.description || "").toLowerCase().indexOf(query) !== -1) {
                        matchedRepos.push({
                            "type": "git_repo",
                            "data": repo
                        });
                        if (matchedRepos.length >= 5)
                            break;
                    }
                }

                var matchedWebHistory = [];
                for (var whi = 0; whi < root.webHistory.length; whi++) {
                    var wh = root.webHistory[whi];
                    if ((wh.query || "").toLowerCase().indexOf(query) !== -1 || (wh.engine || "").toLowerCase().indexOf(query) !== -1) {
                        matchedWebHistory.push({
                            "type": "web_search",
                            "engine": wh.engine,
                            "url": wh.url,
                            "query": wh.query,
                            "is_history": true
                        });
                        if (matchedWebHistory.length >= 3)
                            break;
                    }
                }

                for (var k = 0; k < filteredApps.length; k++) {
                    list.push({
                        "type": "app",
                        "data": filteredApps[k]
                    });
                }

                const matchedWindows = [];
                for (const window of root.activeWindows) {
                    const address = root.normalizeAddress(window.address);
                    if (!/^0x[0-9a-f]+$/.test(address))
                        continue;
                    const webApp = window.class.startsWith("chrome-") ? DesktopEntries.byId(window.class) : null;
                    const title = webApp?.name || window.title;
                    if (!title.toLowerCase().includes(query) && !window.title.toLowerCase().includes(query) && !window.class.toLowerCase().includes(query))
                        continue;
                    matchedWindows.push({
                        type: "action_mode",
                        data: {
                            label: title,
                            icon: "󰖲",
                            hint: "open window",
                            command: ["hyprctl", "dispatch", 'hl.dsp.focus({ window = "address:' + address + '" })']
                        }
                    });
                    if (matchedWindows.length >= 6)
                        break;
                }
                if (matchedActions.length || matchedWindows.length) {
                    if (list.length)
                        list.push({
                            type: "separator"
                        });
                    list = list.concat(matchedActions, matchedWindows);
                }

                if (matchedBookmarks.length > 0) {
                    if (list.length > 0)
                        list.push({
                            "type": "separator"
                        });
                    list.push({
                        "type": "header",
                        "name": "bookmarks"
                    });
                    for (var mb = 0; mb < matchedBookmarks.length; mb++)
                        list.push(matchedBookmarks[mb]);
                }

                if (matchedFiles.length > 0) {
                    if (list.length > 0)
                        list.push({
                            "type": "separator"
                        });
                    list.push({
                        "type": "header",
                        "name": "files"
                    });
                    for (var mf = 0; mf < matchedFiles.length; mf++)
                        list.push(matchedFiles[mf]);
                }

                if (matchedRepos.length > 0) {
                    if (list.length > 0)
                        list.push({
                            "type": "separator"
                        });
                    list.push({
                        "type": "header",
                        "name": "github repos"
                    });
                    for (var mr = 0; mr < matchedRepos.length; mr++)
                        list.push(matchedRepos[mr]);
                }

                if (list.length > 0)
                    list.push({
                        "type": "separator"
                    });
                for (var mw = 0; mw < matchedWebHistory.length; mw++)
                    list.push(matchedWebHistory[mw]);

                // Direct web search action fallback right inside root search
                list.push({
                    "type": "web_search",
                    "engine": "duckduckgo",
                    "url": "https://duckduckgo.com/?q=" + encodeURIComponent(root.rawSearchQuery.trim()),
                    "query": root.rawSearchQuery.trim(),
                    "is_history": false
                });
            }
            root.displayList = list;
        }
        if (preserveSelection && prevItem) {
            for (var pIdx = 0; pIdx < list.length; pIdx++) {
                var cand = list[pIdx];
                if (cand && cand.type === prevItem.type && JSON.stringify(cand) === JSON.stringify(prevItem)) {
                    root.selectedIndex = pIdx;
                    return;
                }
            }
        }
        selectFirstApp();
    }

    function selectFirstApp() {
        var list = root.displayList;
        for (var i = 0; i < list.length; i++) {
            if (isSelectableItem(list[i])) {
                root.selectedIndex = i;
                return;
            }
        }
        root.selectedIndex = 0;
    }

    function moveSelection(direction) {
        const list = root.displayList;
        for (let offset = 1; offset <= list.length; offset++) {
            const idx = (root.selectedIndex + direction * offset + list.length) % list.length;
            if (isSelectableItem(list[idx])) {
                root.selectedIndex = idx;
                return;
            }
        }
    }

    function launchApp(app) {
        Quickshell.execDetached([root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--launch", app.name]);
        if (app.webapp_id)
            root.pendingCommand = root.wabiDesktop.concat(["webapp", "open", app.webapp_id]);
        else
            Quickshell.execDetached(["sh", "-c", app.exec + " &"]);
        root.requestClose();
        root.launchPendingCommand();
    }

    function focusWorkspaceAndClose(wsId) {
        Quickshell.execDetached(["hyprctl", "dispatch", "hl.dsp.focus({workspace=" + wsId + "})"]);
        root.requestClose();
    }

    function normalizeAddress(address) {
        if (!address)
            return "";

        var addressString = String(address).toLowerCase();
        if (!addressString.startsWith("0x"))
            addressString = "0x" + addressString;

        return addressString;
    }

    function getToplevelForAddress(address) {
        const values = ToplevelManager.toplevels.values;
        const targetAddr = root.normalizeAddress(address);
        for (var i = 0; i < values.length; i++) {
            const tl = values[i];
            if (tl.HyprlandToplevel) {
                var tlAddr = tl.HyprlandToplevel.address;
                var tlAddrStr = "";
                if (typeof tlAddr === "number") {
                    tlAddrStr = "0x" + tlAddr.toString(16);
                } else {
                    tlAddrStr = String(tlAddr).toLowerCase();
                    if (!tlAddrStr.startsWith("0x"))
                        tlAddrStr = "0x" + tlAddrStr;
                }
                if (tlAddrStr === targetAddr)
                    return tl;
            }
        }
        return null;
    }

    function iconExists(iconName) {
        if (!iconName)
            return false;

        var path = Quickshell.iconPath(iconName, true);
        return path && path.length > 0 && !String(path).includes("image-missing");
    }

    function iconFromString(value) {
        if (!value)
            return "";

        var name = String(value);
        var entry = DesktopEntries.byId(name);
        if (entry && entry.icon && root.iconExists(entry.icon))
            return entry.icon;

        var substitutions = {
            "code": "visual-studio-code",
            "code-url-handler": "visual-studio-code",
            "code-insiders": "visual-studio-code-insiders",
            "codium": "vscodium",
            "footclient": "foot",
            "ghostty": "com.mitchellh.ghostty",
            "google-chrome": "google-chrome",
            "kitty": "kitty",
            "org.wezfurlong.wezterm": "org.wezfurlong.wezterm",
            "steam": "steam",
            "vesktop": "vesktop",
            "wezterm": "org.wezfurlong.wezterm",
            "zen": "zen-browser"
        };
        var lower = name.toLowerCase();
        if (substitutions[name] && root.iconExists(substitutions[name]))
            return substitutions[name];

        if (substitutions[lower] && root.iconExists(substitutions[lower]))
            return substitutions[lower];

        if (root.iconExists(name))
            return name;

        if (root.iconExists(lower))
            return lower;

        var lastDomainPart = name.split(".").pop();
        if (root.iconExists(lastDomainPart))
            return lastDomainPart;

        if (root.iconExists(lastDomainPart.toLowerCase()))
            return lastDomainPart.toLowerCase();

        var kebab = lower.replace(/\s+/g, "-").replace(/_/g, "-");
        if (root.iconExists(kebab))
            return kebab;

        var heuristicEntry = DesktopEntries.heuristicLookup(name);
        if (heuristicEntry && heuristicEntry.icon && root.iconExists(heuristicEntry.icon))
            return heuristicEntry.icon;

        return "";
    }

    function getWindowIconPath(win) {
        var candidates = [win ? win.class : "", win ? win.initialClass : "", win ? win.initialTitle : "", win ? win.title : ""];
        for (var i = 0; i < candidates.length; i++) {
            var iconName = root.iconFromString(candidates[i]);
            if (iconName) {
                if (iconName.startsWith("/"))
                    return "file://" + iconName;

                return "image://icon/" + iconName;
            }
        }
        return "image://icon/application-x-executable";
    }

    function resolveAppIconSource(appData) {
        if (!appData)
            return "image://icon/application-x-executable";
        var raw = String(appData.icon || "").trim();
        if (raw !== "") {
            if (raw.startsWith("/"))
                return "file://" + raw;
            if (root.iconExists(raw))
                return "image://icon/" + raw;
        }
        var byName = root.iconFromString(appData.name || "");
        if (byName)
            return byName.startsWith("/") ? ("file://" + byName) : ("image://icon/" + byName);
        var execCmd = String(appData.exec || "").trim().split(/\s+/)[0] || "";
        var execBase = execCmd.split("/").pop();
        var byExec = root.iconFromString(execBase);
        if (byExec)
            return byExec.startsWith("/") ? ("file://" + byExec) : ("image://icon/" + byExec);
        return "image://icon/application-x-executable";
    }

    Component.onCompleted: {
        actionCatalogProc.running = true;
        getAppsProc.running = true;
        getRecentsProc.running = true;
        gitRepoListProc.running = true;
    }

    Theme {
        id: theme
    }

    component AccentIcon: Image {
        layer.enabled: status === Image.Ready
        layer.effect: MultiEffect {
            colorization: 1
            colorizationColor: theme.accent
        }
    }

    IpcHandler {
        function close() {
            root.requestClose();
        }

        function open() {
            root.requestOpen();
        }

        function openScope(scope: string): void {
            root.requestOpen();
            if (scope && scope !== "root")
                root.enterScope(scope);
        }

        function toggleScope(scope: string): void {
            root.requestToggleScope(scope);
        }

        function toggle() {
            root.requestToggle();
        }

        target: "apps_popup"
    }

    Process {
        id: actionCatalogProc
        command: root.wabiDesktop.concat(["launcher", "entries"])

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.actionCatalog = JSON.parse(text);
                } catch (error) {
                    console.warn("Meta+Q action catalog:", error);
                }
            }
        }
    }

    Process {
        id: recordingStatusProc
        command: root.wabiDesktop.concat(["record", "status"])

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.recording = JSON.parse(text).is_recording === true;
                } catch (error) {
                    console.warn("Meta+Q recording status:", error);
                }
            }
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.launcherMapped
        onTriggered: recordingStatusProc.running = true
    }

    Process {
        id: actionStatusProc
        command: root.wabiDesktop.concat(["launcher", "status"])

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.actionStatus = JSON.parse(text);
                } catch (error) {
                    console.warn("Meta+Q action status:", error);
                }
            }
        }
    }

    Process {
        id: getAppsProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_apps_list"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    root.mostUsed = data.most_used || [];
                    root.apps = data.all_apps || [];
                    root.webHistory = data.web_history || [];
                    root.fileHistory = data.file_history || [];
                    root.bookmarks = data.bookmarks || [];
                    root.filterApps();
                    root.isLoaded = true;
                } catch (e) {
                    console.log("Failed to parse apps: " + e);
                }
            }
        }
    }

    Process {
        id: addBookmarkProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--add-bookmark", ""]
        running: false
        onRunningChanged: {
            if (!running) {
                getAppsProc.running = false;
                getAppsProc.running = true;
                root.activeScope = "bookmarks";
                root.searchQuery = "";
                root.rawSearchQuery = "";
                root.resetSearchInput("");
            }
        }
    }

    Process {
        id: deleteBookmarkProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--delete-bookmark", ""]
        running: false
        onRunningChanged: {
            if (!running) {
                getAppsProc.running = false;
                getAppsProc.running = true;
            }
        }
    }

    Process {
        id: clearBookmarksProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--clear-bookmarks"]
        running: false
        onRunningChanged: {
            if (!running) {
                root.bookmarks = [];
                rebuildDisplayList();
            }
        }
    }

    Process {
        id: clearHistoryProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--clear-history"]
        running: false
        onRunningChanged: {
            if (!running) {
                root.webHistory = [];
                root.rebuildDisplayList();
            }
        }
    }

    Process {
        id: clearFileHistoryProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_apps_list", "--clear-file-history"]
        running: false
        onRunningChanged: {
            if (!running) {
                root.fileHistory = [];
                rebuildDisplayList();
            }
        }
    }

    Process {
        id: fileIndexProc
        command: root.wabiDesktop.concat(["files", "refresh"])

        stdout: StdioCollector {
            onStreamFinished: {
                if (text.trim() === "true" && root.fileQuery) {
                    if (fileSearchProc.running)
                        fileSearchProc.refreshPending = true;
                    else
                        fileSearchDebounce.restart();
                }
            }
        }

        stderr: StdioCollector {
            onStreamFinished: {
                if (text.trim())
                    console.warn("Meta+Q home file index:", text.trim());
            }
        }
    }

    Process {
        id: fileSearchProc

        property string pendingQuery: ""
        property bool refreshPending: false
        command: root.wabiDesktop.concat(["files", "search", pendingQuery])

        stdout: StdioCollector {
            id: fileSearchOutput
        }

        stderr: StdioCollector {
            id: fileSearchStderr
        }

        onExited: (code, _) => {
            if (root.fileQuery && pendingQuery === root.fileQuery) {
                try {
                    if (code !== 0)
                        throw new Error(fileSearchStderr.text.trim());
                    root.fileResults = JSON.parse(fileSearchOutput.text);
                    root.fileResultsQuery = pendingQuery;
                    root.fileSearchError = "";
                } catch (error) {
                    root.fileSearchError = "could not search home files";
                    console.warn("Meta+Q file search:", error);
                }
                root.rebuildDisplayList(true);
            }
            if (root.fileQuery && (pendingQuery !== root.fileQuery || refreshPending) && root.fileSearchError === "")
                fileSearchDebounce.restart();
            refreshPending = false;
        }
    }

    Process {
        id: getRecentsProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_recents_list"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    var data = JSON.parse(this.text);
                    root.activeWindows = data.clients || [];
                    if (root.effectiveScope === "root" && root.searchQuery.trim())
                        root.rebuildDisplayList(true);
                } catch (e) {
                    console.log("Failed to parse recents in apps_popup: " + e);
                }
            }
        }
    }

    Timer {
        id: searchDebounce

        interval: 150
        repeat: false
        onTriggered: root.filterApps()
    }

    Timer {
        id: fileSearchDebounce

        interval: 120
        repeat: false
        onTriggered: {
            if (root.fileQuery && !fileSearchProc.running) {
                fileSearchProc.pendingQuery = root.fileQuery;
                fileSearchProc.running = true;
            }
        }
    }

    Timer {
        id: gitRepoSearchDebounce

        interval: 400
        repeat: false
        onTriggered: {
            if (!root.isGitRepoMode)
                return;
            var query = root.searchQuery.trim();
            var gitQuery = query.startsWith("#") ? query.substring(1).trim() : query;
            if (gitQuery !== "") {
                gitRepoSearchProc.running = false;
                gitRepoSearchProc.command = [root.homeDir + "/.config/quickshell/apps_popup/get_github_repos", "--search-repos", gitQuery];
                gitRepoSearchProc.running = true;
            }
        }
    }

    Process {
        id: gitRepoListProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_github_repos", "--list-repos"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.gitRepos = JSON.parse(this.text) || [];
                    if (root.isGitRepoMode || (root.effectiveScope === "root" && root.searchQuery.trim() !== ""))
                        root.rebuildDisplayList(true);
                } catch (e) {
                    console.log("Failed to parse git repos: " + e);
                }
            }
        }
    }

    Process {
        id: gitRepoRefreshProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_github_repos", "--refresh-repos"]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.gitRepos = JSON.parse(this.text) || [];
                    if (root.isGitRepoMode || (root.effectiveScope === "root" && root.searchQuery.trim() !== ""))
                        root.rebuildDisplayList(true);
                } catch (e) {
                    console.log("Failed to parse git repos: " + e);
                }
            }
        }
    }

    Process {
        id: gitRepoSearchProc

        command: [root.homeDir + "/.config/quickshell/apps_popup/get_github_repos", "--search-repos", ""]
        running: false

        stdout: StdioCollector {
            onStreamFinished: {
                if (!root.isGitRepoMode || root.searchQuery.trim().replace(/^#\s*/, "") !== gitRepoSearchProc.command[2])
                    return;
                try {
                    var results = JSON.parse(this.text) || [];
                    var list = [];
                    for (var i = 0; i < results.length; i++) {
                        list.push({
                            "type": "git_repo",
                            "data": results[i]
                        });
                    }
                    root.displayList = list;
                    root.selectFirstApp();
                } catch (e) {
                    console.log("Failed to parse git repo search: " + e);
                }
            }
        }
    }

    Variants {
        id: launcherWindows
        model: Quickshell.screens

        delegate: Component {
            PanelWindow {
                id: win

                required property var modelData
                property bool startHidden: Quickshell.env("QS_START_HIDDEN") === "1"
                visible: !startHidden
                property bool isClosing: false
                readonly property int endStub: 8
                readonly property int cardWidth: 256
                readonly property int maxCardHeight: Math.min(540, Math.max(260, modelData.height - 60))
                readonly property int cardHeight: Math.min(maxCardHeight, cardContent.implicitHeight + cardContent.anchors.topMargin + cardContent.anchors.bottomMargin)
                property real animOpacity: 0
                property real animSlideX: -240
                property real animSlideY: -360
                property real animProgress: 0

                function closePopup() {
                    if (isClosing || !win.visible)
                        return;

                    isClosing = true;
                    exitAnim.start();
                }

                function openPopup() {
                    isClosing = false;
                    win.visible = true;
                    root.directScopeMode = false;
                    root.activeScope = "root";
                    root.searchQuery = "";
                    root.rawSearchQuery = "";
                    root.selectedActiveWindowIndex = -1;
                    root.filterApps();
                    root.selectFirstApp();
                    if (searchInput) {
                        searchInput.text = "";
                        searchInput.forceActiveFocus();
                        Qt.callLater(() => {
                            if (searchInput)
                                searchInput.forceActiveFocus();
                        });
                    }
                    if (mainList)
                        mainList.positionViewAtIndex(0, ListView.Beginning);
                    if (!getRecentsProc.running) {
                        getRecentsProc.running = true;
                    }
                    if (!getAppsProc.running) {
                        getAppsProc.running = true;
                    }
                    win.animOpacity = 0;
                    win.animSlideX = -win.cardWidth;
                    win.animSlideY = -Math.max(120, win.cardHeight);
                    win.animProgress = 0;
                    introAnim.restart();
                }

                function togglePopup() {
                    if (win.visible && !isClosing) {
                        closePopup();
                    } else {
                        openPopup();
                    }
                }

                function toggleScopePopup(scope) {
                    if (win.visible && !isClosing && root.activeScope === scope) {
                        closePopup();
                    } else {
                        if (!win.visible || isClosing)
                            openPopup();
                        if (scope && scope !== "root") {
                            root.enterScope(scope);
                            root.directScopeMode = true;
                        }
                        if (searchInput)
                            searchInput.forceActiveFocus();
                    }
                }

                screen: modelData
                WlrLayershell.namespace: theme.floatingMode ? "quickshell-attached-top" : "quickshell-attached"
                WlrLayershell.layer: WlrLayer.Top
                WlrLayershell.keyboardFocus: win.visible && !win.isClosing ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
                exclusionMode: PanelWindow.ExclusionMode.Ignore
                focusable: true
                color: "transparent"
                implicitWidth: cardWidth + 1
                implicitHeight: cardViewport.height + 1
                Component.onCompleted: {
                    if (win.visible) {
                        win.animSlideX = -win.cardWidth;
                        win.animSlideY = -Math.max(120, win.cardHeight);
                        introAnim.start();
                        searchInput.forceActiveFocus();
                    }
                }

                Connections {
                    function onRequestClose() {
                        win.closePopup();
                    }

                    function onRequestOpen() {
                        win.openPopup();
                    }

                    function onRequestToggle() {
                        win.togglePopup();
                    }

                    function onRequestToggleScope(scope) {
                        win.toggleScopePopup(scope);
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
                        property: "animOpacity"
                        from: 0
                        to: 1
                        duration: 140
                        easing.type: Easing.OutCubic
                    }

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
                }

                ParallelAnimation {
                    id: exitAnim

                    onStopped: {
                        if (root.stayResident) {
                            win.visible = false;
                            isClosing = false;
                        } else {
                            Qt.quit();
                        }
                    }

                    NumberAnimation {
                        target: win
                        property: "animOpacity"
                        from: 1
                        to: 0
                        duration: 120
                        easing.type: Easing.InCubic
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
                }

                HyprlandFocusGrab {
                    active: win.visible && !win.isClosing
                    windows: [win]
                    onCleared: {
                        if (win.visible && !win.isClosing) {
                            console.log("apps_popup: focus grab cleared, closing popup");
                            win.closePopup();
                        }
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

                    x: theme.floatingMode ? win.endStub : 1
                    y: theme.floatingMode ? 1 : win.endStub
                    width: win.cardWidth
                    height: win.cardHeight
                    clip: true

                    Behavior on height {
                        NumberAnimation {
                            duration: 180
                            easing.type: Easing.OutCubic
                        }
                    }

                    Rectangle {
                        id: mainContainer

                        x: theme.floatingMode ? 0 : (win.animSlideX - (barAttachment.expanded ? 1 : 0))
                        y: theme.floatingMode ? (win.animSlideY - (barAttachment.expanded ? 1 : 0)) : 0
                        width: parent.width + (!theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        height: parent.height + (theme.floatingMode && barAttachment.expanded ? 1 : 0)
                        opacity: win.animOpacity
                        color: theme.popupBgColor
                        border.width: 1
                        border.color: theme.accent
                        radius: 0
                        focus: true
                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                if (!root.goBack())
                                    win.closePopup();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Backspace && searchInput.text === "" && root.activeScope !== "root" && !root.directScopeMode) {
                                root.goBack();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up) {
                                if (event.modifiers & Qt.ShiftModifier) {
                                    if (activeWindowsArea.visible) {
                                        root.selectedActiveWindowIndex--;
                                        if (root.selectedActiveWindowIndex < -1)
                                            root.selectedActiveWindowIndex = root.activeWindows.length - 1;

                                        if (root.selectedActiveWindowIndex >= 0)
                                            activeWindowsList.positionViewAtIndex(root.selectedActiveWindowIndex, ListView.Contain);
                                    }
                                } else {
                                    root.selectedActiveWindowIndex = -1;
                                    root.moveSelection(-1);
                                    mainList.positionViewAtIndex(root.selectedIndex, ListView.Contain);
                                }
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down) {
                                if (event.modifiers & Qt.ShiftModifier) {
                                    if (activeWindowsArea.visible) {
                                        root.selectedActiveWindowIndex++;
                                        if (root.selectedActiveWindowIndex >= root.activeWindows.length)
                                            root.selectedActiveWindowIndex = -1;

                                        if (root.selectedActiveWindowIndex >= 0)
                                            activeWindowsList.positionViewAtIndex(root.selectedActiveWindowIndex, ListView.Contain);
                                    }
                                } else {
                                    root.selectedActiveWindowIndex = -1;
                                    root.moveSelection(1);
                                    mainList.positionViewAtIndex(root.selectedIndex, ListView.Contain);
                                }
                                event.accepted = true;
                            } else if (((event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) && (event.modifiers & Qt.ShiftModifier)) || (event.key === Qt.Key_Delete)) {
                                var list = root.getActiveDisplayList();
                                if (list.length > 0 && list[root.selectedIndex]) {
                                    var selected = list[root.selectedIndex];
                                    if (selected.type === "bookmark") {
                                        root.deleteBookmark(selected.data.url);
                                        event.accepted = true;
                                    }
                                }
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                if (searchDebounce.running) {
                                    searchDebounce.stop();
                                    root.filterApps();
                                }
                                if (root.selectedActiveWindowIndex >= 0) {
                                    root.focusWorkspaceAndClose(root.activeWindows[root.selectedActiveWindowIndex].workspace_id);
                                } else {
                                    var currentText = searchInput.text.trim();
                                    var list = root.getActiveDisplayList();
                                    if (list.length > 0 && list[root.selectedIndex]) {
                                        var selected = list[root.selectedIndex];
                                        var isStaleBookmark = false;
                                        if ((root.isBookmarkMode || currentText.startsWith("~")) && selected.type === "bookmark") {
                                            var urlToSave = currentText.startsWith("~") ? currentText.substring(1).trim() : currentText;
                                            var queryLower = urlToSave.toLowerCase();
                                            var bmUrl = (selected.data && selected.data.url) ? selected.data.url.toLowerCase() : "";
                                            var bmName = (selected.data && selected.data.name) ? selected.data.name.toLowerCase() : "";
                                            if (urlToSave !== "" && bmUrl.indexOf(queryLower) === -1 && bmName.indexOf(queryLower) === -1)
                                                isStaleBookmark = true;
                                        }
                                        var isStaleWebSearch = false;
                                        if (root.isWebSearchMode && selected.type === "web_search" && !selected.is_history) {
                                            var webQuery = currentText.startsWith("!") ? currentText.substring(1).trim() : currentText;
                                            var selQuery = selected.query || "";
                                            if (selQuery.toLowerCase() !== webQuery.toLowerCase())
                                                isStaleWebSearch = true;
                                        }
                                        if (currentText.startsWith("~") && (selected.type !== "bookmark" || isStaleBookmark) && selected.type !== "add_bookmark") {
                                            var urlToSave2 = currentText.substring(1).trim();
                                            if (urlToSave2 !== "")
                                                root.saveBookmark(urlToSave2);
                                        } else if (root.isWebSearchMode && (selected.type !== "web_search" || isStaleWebSearch) && currentText !== "") {
                                            root.launchWebSearch(currentText);
                                        } else {
                                            if (selected.type === "action_mode")
                                                root.activateLauncherAction(selected.data);
                                            else if (selected.type === "app")
                                                root.launchApp(selected.data);
                                            else if (selected.type === "web_search")
                                                root.launchWebSearchItem(selected);
                                            else if (selected.type === "file")
                                                root.launchFile(selected.data.path, win.modelData.name);
                                            else if (selected.type === "git_repo")
                                                root.launchGitRepo(selected.data.html_url);
                                            else if (selected.type === "bookmark")
                                                root.launchBookmark(selected.data.url);
                                            else if (selected.type === "add_bookmark")
                                                root.saveBookmark(selected.url);
                                        }
                                    } else {
                                        if (currentText.startsWith("~")) {
                                            var urlToSave3 = currentText.substring(1).trim();
                                            if (urlToSave3 !== "")
                                                root.saveBookmark(urlToSave3);
                                        } else if (root.isWebSearchMode && currentText !== "") {
                                            root.launchWebSearch(currentText);
                                        }
                                    }
                                }
                                event.accepted = true;
                            }
                        }

                        ColumnLayout {
                            id: cardContent
                            anchors.fill: parent
                            anchors.margins: 4
                            anchors.bottomMargin: 2
                            spacing: 4

                            // Search Bar (Underline only)
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 16
                                color: "transparent"

                                Text {
                                    id: searchIcon

                                    anchors.left: parent.left
                                    anchors.leftMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.verticalCenterOffset: -1
                                    width: 14
                                    horizontalAlignment: Text.AlignHCenter
                                    text: ""
                                    color: (searchInput.activeFocus && searchInput.text !== "") ? theme.accent : root.mutedAccent
                                    font.family: root.fontName
                                    font.pointSize: 7.5
                                    renderType: Text.NativeRendering
                                }

                                TextInput {
                                    id: searchInput

                                    anchors.left: searchIcon.right
                                    anchors.leftMargin: 6
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    anchors.bottomMargin: 2
                                    verticalAlignment: TextInput.AlignVCenter
                                    color: theme.accent
                                    selectionColor: Qt.alpha(theme.accent, 0.28)
                                    selectedTextColor: theme.accent
                                    font.family: root.fontName
                                    font.pointSize: 8
                                    focus: true
                                    Keys.forwardTo: [mainContainer]
                                    onTextChanged: {
                                        root.rawSearchQuery = text;
                                        root.searchQuery = text.toLowerCase();
                                        searchDebounce.restart();
                                    }

                                    Connections {
                                        function onResetSearchInput(text) {
                                            searchInput.text = text;
                                        }

                                        target: root
                                    }

                                    Text {
                                        text: root.scopePlaceholder()
                                        color: root.mutedAccent
                                        font.family: root.fontName
                                        font.pointSize: 8
                                        visible: searchInput.text === ""
                                        anchors.fill: parent
                                        verticalAlignment: Text.AlignVCenter
                                        renderType: Text.NativeRendering
                                    }
                                }

                                // Underline
                                Rectangle {
                                    anchors.bottom: parent.bottom
                                    width: parent.width
                                    height: 1
                                    color: searchInput.activeFocus ? theme.accent : root.mutedAccent

                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 150
                                            easing.type: Easing.OutQuad
                                        }
                                    }
                                }
                            }

                            // Active Windows Horizontal Row
                            Rectangle {
                                id: activeWindowsArea

                                Layout.fillWidth: true
                                Layout.preferredHeight: 38
                                color: "transparent"
                                visible: root.effectiveScope === "root" && root.activeWindows.length > 0 && root.searchQuery === ""

                                ListView {
                                    id: activeWindowsList

                                    anchors.fill: parent
                                    orientation: ListView.Horizontal
                                    spacing: 6
                                    model: root.activeWindows
                                    clip: true

                                    delegate: Rectangle {
                                        width: 36
                                        height: 36
                                        color: theme.popupBgColor
                                        border.width: 1
                                        border.color: (root.selectedActiveWindowIndex === index || activeWinMouseArea.containsMouse) ? theme.accent : Qt.alpha(theme.accent, 0.25)
                                        radius: 0
                                        clip: true
                                        anchors.verticalCenter: parent ? parent.verticalCenter : undefined

                                        // Draw the window content live
                                        Loader {
                                            anchors.fill: parent
                                            anchors.margins: 1
                                            active: win.visible

                                            sourceComponent: ScreencopyView {
                                                captureSource: root.getToplevelForAddress(modelData.address)
                                                live: win.visible
                                                width: 36
                                                height: 36
                                                constraintSize: Qt.size(width, height)
                                            }
                                        }

                                        // Workspace Badge on Top Right
                                        Rectangle {
                                            anchors.top: parent.top
                                            anchors.right: parent.right
                                            anchors.margins: 1
                                            color: Qt.rgba(theme.bg.r, theme.bg.g, theme.bg.b, 0.75)
                                            width: workspaceText.implicitWidth + 3
                                            height: 8
                                            radius: 0

                                            Text {
                                                id: workspaceText

                                                anchors.centerIn: parent
                                                text: modelData.workspace_roman
                                                color: theme.accent
                                                font.family: root.fontName
                                                font.pointSize: 4.5
                                                font.bold: true
                                                renderType: Text.NativeRendering
                                            }
                                        }

                                        // App Icon Badge on Bottom Left
                                        Rectangle {
                                            width: 10
                                            height: 10
                                            color: theme.popupBgColor
                                            radius: 0
                                            anchors.bottom: parent.bottom
                                            anchors.left: parent.left
                                            anchors.margins: 1

                                            AccentIcon {
                                                anchors.fill: parent
                                                anchors.margins: 1
                                                fillMode: Image.PreserveAspectFit
                                                source: root.getWindowIconPath(modelData)
                                            }
                                        }

                                        MouseArea {
                                            id: activeWinMouseArea

                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onEntered: {
                                                root.selectedActiveWindowIndex = index;
                                            }
                                            onClicked: {
                                                root.focusWorkspaceAndClose(modelData.workspace_id);
                                            }
                                        }

                                        Behavior on border.color {
                                            ColorAnimation {
                                                duration: 150
                                                easing.type: Easing.OutQuad
                                            }
                                        }
                                    }
                                }
                            }

                            // Breadcrumb / Back bar when inside a nested action scope
                            Rectangle {
                                id: breadcrumbBar

                                Layout.fillWidth: true
                                Layout.preferredHeight: 16
                                visible: root.activeScope !== "root" && !root.directScopeMode
                                color: backHover.containsMouse ? Qt.alpha(theme.accent, 0.12) : "transparent"
                                border.width: 0
                                radius: 0

                                Row {
                                    anchors.left: parent.left
                                    anchors.leftMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 6

                                    Text {
                                        width: 14
                                        horizontalAlignment: Text.AlignHCenter
                                        text: ""
                                        color: theme.accent
                                        font.family: root.fontName
                                        font.pointSize: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        renderType: Text.NativeRendering
                                    }

                                    Text {
                                        text: "Back  ›  " + root.scopeTitle(root.activeScope)
                                        color: theme.accent
                                        font.family: root.fontName
                                        font.pointSize: 7
                                        font.bold: true
                                        anchors.verticalCenter: parent.verticalCenter
                                        renderType: Text.NativeRendering
                                    }
                                }

                                Text {
                                    anchors.right: parent.right
                                    anchors.rightMargin: 6
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "esc"
                                    color: root.mutedAccent
                                    font.family: root.fontName
                                    font.pointSize: 6.5
                                    renderType: Text.NativeRendering
                                }

                                MouseArea {
                                    id: backHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.goBack()
                                }
                            }

                            // List view
                            // Shared list delegate
                            Component {
                                id: listDelegate

                                Rectangle {
                                    width: listContainer.width - (mainList.contentHeight > mainList.height + 1 ? 6 : 0)
                                    height: root.resultRowHeight(modelData)
                                    color: root.isSelectableItem(modelData) && root.selectedIndex === index ? Qt.alpha(theme.accent, 0.12) : "transparent"
                                    radius: 0

                                    // 1. Header Type
                                    Item {
                                        visible: modelData.type === "header"
                                        anchors.fill: parent

                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 4
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: modelData.name || ""
                                            color: root.mutedAccent
                                            font.family: root.fontName
                                            font.pointSize: 7
                                            font.bold: true
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    // 2. Separator Type
                                    Rectangle {
                                        visible: modelData.type === "separator"
                                        width: listContainer.width
                                        height: 1
                                        color: theme.accent
                                        opacity: 0.25
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    // 3. App Type (with app icon)
                                    Row {
                                        visible: modelData.type === "app"
                                        width: parent.width - 8
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.leftMargin: 4
                                        spacing: 6

                                        AccentIcon {
                                            width: 14
                                            height: 14
                                            anchors.verticalCenter: parent.verticalCenter
                                            source: modelData.type === "app" ? root.resolveAppIconSource(modelData.data) : ""
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true
                                            smooth: true
                                            onStatusChanged: {
                                                if (status === Image.Error && source !== "image://icon/application-x-executable")
                                                    source = "image://icon/application-x-executable";
                                            }
                                        }

                                        Text {
                                            text: (modelData.data && modelData.data.name) ? modelData.data.name.toLowerCase() : ""
                                            color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                            font.family: root.fontName
                                            font.pointSize: 7
                                            elide: Text.ElideRight
                                            width: 122
                                            anchors.verticalCenter: parent.verticalCenter
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }

                                        Text {
                                            text: (modelData.data && modelData.data.exec) ? modelData.data.exec.toLowerCase() : ""
                                            color: theme.accent
                                            font.family: root.fontName
                                            font.pointSize: 6.5
                                            opacity: root.selectedIndex === index ? 0.76 : 0.58
                                            elide: Text.ElideRight
                                            width: Math.max(20, parent.width - 148)
                                            anchors.verticalCenter: parent.verticalCenter
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }

                                            Behavior on opacity {
                                                NumberAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }
                                    }

                                    // 3b. Launcher actions and submenus
                                    Item {
                                        visible: modelData.type === "action_mode"
                                        anchors.fill: parent
                                        anchors.leftMargin: 4
                                        anchors.rightMargin: 6

                                        RowLayout {
                                            id: actionLayout
                                            anchors.left: parent.left
                                            anchors.right: actionChevron.left
                                            anchors.rightMargin: 6
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 6

                                            Text {
                                                Layout.preferredWidth: 14
                                                Layout.alignment: Qt.AlignVCenter
                                                horizontalAlignment: Text.AlignHCenter
                                                text: (modelData.data && modelData.data.icon) ? modelData.data.icon : ""
                                                color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                                font.family: root.fontName
                                                font.pointSize: 8
                                                renderType: Text.NativeRendering
                                            }

                                            Text {
                                                Layout.alignment: Qt.AlignVCenter
                                                Layout.maximumWidth: Math.max(0, actionLayout.width - (modelData.data?.hint ? 62 : 20))
                                                text: modelData.data?.label?.toLowerCase() || ""
                                                elide: Text.ElideRight
                                                color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                                font.family: root.fontName
                                                font.pointSize: 7
                                                font.bold: true
                                                renderType: Text.NativeRendering
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                Layout.alignment: Qt.AlignVCenter
                                                text: (modelData.data && modelData.data.hint) ? modelData.data.hint : ""
                                                color: theme.accent
                                                opacity: root.selectedIndex === index ? 0.76 : 0.58
                                                font.family: root.fontName
                                                font.pointSize: 6.5
                                                elide: Text.ElideRight
                                                renderType: Text.NativeRendering
                                            }
                                        }

                                        Text {
                                            id: actionChevron
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: modelData.type === "action_mode" && modelData.data.scope ? "" : ""
                                            color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                            font.family: root.fontName
                                            font.pointSize: 7.5
                                            renderType: Text.NativeRendering
                                        }
                                    }

                                    // 4. Web Search Type
                                    Row {
                                        visible: modelData.type === "web_search"
                                        width: parent.width - 8
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.leftMargin: 4
                                        spacing: 6

                                        Text {
                                            width: 14
                                            horizontalAlignment: Text.AlignHCenter
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "󰖟"
                                            color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                            font.family: root.fontName
                                            font.pointSize: 8
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }

                                        Text {
                                            text: (modelData.type === "web_search" && modelData.engine) ? (modelData.query ? ("search '" + modelData.query.toLowerCase() + "' on " + modelData.engine.toLowerCase()) : ("type to search on " + modelData.engine.toLowerCase() + "...")) : ""
                                            color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                            font.family: root.fontName
                                            font.pointSize: 7
                                            elide: Text.ElideRight
                                            width: Math.max(20, parent.width - 20)
                                            anchors.verticalCenter: parent.verticalCenter
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }
                                    }

                                    RowLayout {
                                        id: fileResult
                                        visible: modelData.type === "file"
                                        readonly property bool hasPreview: visible && root.hasFilePreview(modelData)
                                        readonly property string path: modelData.data?.path || ""
                                        anchors.fill: parent
                                        anchors.leftMargin: 4
                                        anchors.rightMargin: 4
                                        spacing: 6

                                        Item {
                                            Layout.preferredWidth: fileResult.hasPreview ? 34 : 14
                                            Layout.preferredHeight: fileResult.hasPreview ? 32 : 16

                                            Image {
                                                id: filePreview
                                                anchors.fill: parent
                                                source: fileResult.hasPreview ? root.filePreviewUrl(fileResult.path) : ""
                                                sourceSize: Qt.size(72, 64)
                                                fillMode: Image.PreserveAspectFit
                                                asynchronous: true
                                            }

                                            Text {
                                                anchors.centerIn: parent
                                                visible: filePreview.status !== Image.Ready
                                                text: fileResult.hasPreview ? "󰋩" : "󰈔"
                                                color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                                font.family: root.fontName
                                                font.pointSize: 8
                                            }
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 1

                                            Text {
                                                Layout.fillWidth: true
                                                text: modelData.data?.name || ""
                                                color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                                font.family: root.fontName
                                                font.pointSize: 7
                                                elide: Text.ElideRight
                                            }

                                            Text {
                                                Layout.fillWidth: true
                                                visible: fileResult.hasPreview
                                                text: fileResult.path.substring(0, fileResult.path.lastIndexOf("/"))
                                                color: root.mutedAccent
                                                font.family: root.fontName
                                                font.pointSize: 6
                                                elide: Text.ElideMiddle
                                            }
                                        }

                                        Text {
                                            visible: !fileResult.hasPreview
                                            Layout.preferredWidth: 105
                                            text: fileResult.path.substring(0, fileResult.path.lastIndexOf("/"))
                                            color: root.mutedAccent
                                            font.family: root.fontName
                                            font.pointSize: 6
                                            elide: Text.ElideMiddle
                                        }
                                    }

                                    // 6. Git Repo Type
                                    Row {
                                        visible: modelData.type === "git_repo"
                                        width: parent.width - 8
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.leftMargin: 4
                                        spacing: 6

                                        Text {
                                            width: 14
                                            horizontalAlignment: Text.AlignHCenter
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "󰊤"
                                            color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                            font.family: root.fontName
                                            font.pointSize: 8
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }

                                        Text {
                                            text: {
                                                if (!modelData.data)
                                                    return "";

                                                var name = modelData.data.name || "";
                                                var owner = modelData.data.owner_login || "";
                                                var stars = modelData.data.stars || 0;
                                                var lang = modelData.data.language || "";
                                                var info = owner + "/" + name;
                                                if (stars > 0)
                                                    info += "  ★ " + stars;

                                                if (lang)
                                                    info += "  " + lang;

                                                return info;
                                            }
                                            color: theme.accent
                                            font.family: root.fontName
                                            font.pointSize: 7
                                            opacity: root.selectedIndex === index ? 1 : 0.72
                                            elide: Text.ElideRight
                                            width: Math.max(20, parent.width - 20)
                                            anchors.verticalCenter: parent.verticalCenter
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }

                                            Behavior on opacity {
                                                NumberAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }
                                    }

                                    // 7. Bookmark Type
                                    Row {
                                        visible: modelData.type === "bookmark"
                                        width: parent.width - 8
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.leftMargin: 4
                                        spacing: 6

                                        Text {
                                            width: 14
                                            horizontalAlignment: Text.AlignHCenter
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: ""
                                            color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                            font.family: root.fontName
                                            font.pointSize: 8
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }

                                        Text {
                                            text: {
                                                if (!modelData.data)
                                                    return "";

                                                var name = modelData.data.name || "";
                                                var url = modelData.data.url || "";
                                                return name + "  " + url;
                                            }
                                            color: theme.accent
                                            font.family: root.fontName
                                            font.pointSize: 7
                                            opacity: root.selectedIndex === index ? 1 : 0.72
                                            elide: Text.ElideRight
                                            width: Math.max(20, parent.width - 36)
                                            anchors.verticalCenter: parent.verticalCenter
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }

                                            Behavior on opacity {
                                                NumberAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }
                                    }

                                    // Small delete indicator or button on the right
                                    Text {
                                        text: ""
                                        color: root.mutedAccent
                                        font.family: root.fontName
                                        font.pointSize: 7
                                        opacity: root.selectedIndex === index ? 0.8 : 0
                                        visible: modelData.type === "bookmark" && root.selectedIndex === index
                                        renderType: Text.NativeRendering
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.rightMargin: 8

                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                root.deleteBookmark(modelData.data.url);
                                            }
                                        }
                                    }

                                    // 8. Add Bookmark Type
                                    Row {
                                        visible: modelData.type === "add_bookmark"
                                        width: parent.width - 8
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.leftMargin: 4
                                        spacing: 6

                                        Text {
                                            width: 14
                                            horizontalAlignment: Text.AlignHCenter
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "󰐕"
                                            color: root.selectedIndex === index ? theme.accent : root.mutedAccent
                                            font.family: root.fontName
                                            font.pointSize: 8
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }

                                        Text {
                                            text: "save bookmark '" + (modelData.url || "") + "'"
                                            color: theme.accent
                                            font.family: root.fontName
                                            font.pointSize: 7
                                            opacity: root.selectedIndex === index ? 1 : 0.72
                                            elide: Text.ElideRight
                                            width: Math.max(20, parent.width - 20)
                                            anchors.verticalCenter: parent.verticalCenter
                                            renderType: Text.NativeRendering

                                            Behavior on color {
                                                ColorAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }

                                            Behavior on opacity {
                                                NumberAnimation {
                                                    duration: 120
                                                    easing.type: Easing.OutQuad
                                                }
                                            }
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        enabled: root.isSelectableItem(modelData)
                                        hoverEnabled: true
                                        onEntered: {
                                            root.selectedIndex = index;
                                            root.selectedActiveWindowIndex = -1;
                                        }
                                        onClicked: {
                                            if (modelData.type === "action_mode")
                                                root.activateLauncherAction(modelData.data);
                                            else if (modelData.type === "app")
                                                root.launchApp(modelData.data);
                                            else if (modelData.type === "web_search")
                                                root.launchWebSearchItem(modelData);
                                            else if (modelData.type === "file")
                                                root.launchFile(modelData.data.path, win.modelData.name);
                                            else if (modelData.type === "git_repo")
                                                root.launchGitRepo(modelData.data.html_url);
                                            else if (modelData.type === "bookmark")
                                                root.launchBookmark(modelData.data.url);
                                            else if (modelData.type === "add_bookmark")
                                                root.saveBookmark(modelData.url);
                                        }
                                    }

                                    Behavior on color {
                                        ColorAnimation {
                                            duration: 120
                                            easing.type: Easing.OutQuad
                                        }
                                    }
                                }
                            }

                            // Unified multipurpose launcher list
                            Item {
                                id: listContainer

                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                Layout.preferredHeight: {
                                    if (!root.isLoaded)
                                        return 240;
                                    const rows = root.displayList;
                                    return rows.reduce((height, row) => height + root.resultRowHeight(row), 0) + Math.max(0, rows.length - 1) * mainList.spacing;
                                }
                                clip: true

                                ListView {
                                    id: mainList

                                    anchors.fill: parent
                                    model: root.displayList
                                    spacing: root.isActionMenu ? 1 : 2
                                    clip: true
                                    boundsBehavior: Flickable.StopAtBounds
                                    delegate: listDelegate
                                    onModelChanged: mainList.positionViewAtIndex(Math.max(0, root.selectedIndex), ListView.Contain)
                                }

                                Rectangle {
                                    visible: mainList.contentHeight > mainList.height + 1
                                    anchors.right: parent.right
                                    width: 2
                                    y: mainList.visibleArea.yPosition * parent.height
                                    height: Math.max(18, mainList.visibleArea.heightRatio * parent.height)
                                    color: theme.accent
                                    opacity: 0.45
                                }

                                Behavior on implicitHeight {
                                    NumberAnimation {
                                        duration: 180
                                        easing.type: Easing.OutCubic
                                    }
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                Layout.leftMargin: 4
                                Layout.rightMargin: 4
                                visible: !root.isActionMenu && (root.isBookmarkMode || root.isGitRepoMode || root.isFileSearchMode || root.isWebSearchMode || root.effectiveScope === "apps" || root.searchQuery.trim() !== "")

                                Text {
                                    text: root.isBookmarkMode ? root.bookmarks.length + " bookmarks" : (root.isGitRepoMode ? root.gitRepos.length + " repos" : (root.isFileSearchMode ? (root.fileQuery ? (root.fileResultsQuery === root.fileQuery ? root.fileResults.length + " file results shown" : "") : root.fileHistory.length + " recent files") : (root.isWebSearchMode ? root.webHistory.length + " histories in websearch" : (root.effectiveScope === "root" ? root.displayList.filter(root.isSelectableItem).length + " results" : (root.searchQuery.trim() !== "" ? root.filteredApps.length : root.apps.length) + " applications found"))))
                                    font.family: root.fontName
                                    font.pointSize: 8
                                    font.italic: true
                                    color: root.mutedAccent
                                    renderType: Text.NativeRendering
                                    Layout.fillWidth: true
                                }

                                Text {
                                    visible: root.isBookmarkMode && root.bookmarks.length > 0
                                    text: "clear"
                                    font.family: root.fontName
                                    font.pointSize: 8
                                    font.italic: true
                                    color: root.mutedAccent
                                    renderType: Text.NativeRendering

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: clearBookmarksProc.running = true
                                    }
                                }

                                Text {
                                    visible: root.isWebSearchMode && root.webHistory.length > 0
                                    text: "clear"
                                    font.family: root.fontName
                                    font.pointSize: 8
                                    font.italic: true
                                    color: root.mutedAccent
                                    renderType: Text.NativeRendering

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: clearHistoryProc.running = true
                                    }
                                }

                                Text {
                                    visible: root.isFileSearchMode && root.fileHistory.length > 0
                                    text: "clear"
                                    font.family: root.fontName
                                    font.pointSize: 8
                                    font.italic: true
                                    color: root.mutedAccent
                                    renderType: Text.NativeRendering

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: clearFileHistoryProc.running = true
                                    }
                                }

                                Text {
                                    visible: root.isGitRepoMode
                                    text: "refresh"
                                    font.family: root.fontName
                                    font.pointSize: 8
                                    font.italic: true
                                    color: root.mutedAccent
                                    renderType: Text.NativeRendering

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: gitRepoRefreshProc.running = true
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
