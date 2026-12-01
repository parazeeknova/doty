.pragma library
.import "Security.js" as Security
.import "Markup.js" as Markup
.import "Detect.js" as Detect

var QSIMAGE = /^image:\/\/qsimage\/[0-9]+\/[0-9]+$/;
var RESTORE_GRACE = 20000;
var DUPLICATE_WINDOW = 2;
var MAX_LIVE = 100;
var MAX_HISTORY = 100;
var HISTORY_TTL = 86400; // 24h in seconds

function extractSenderActions(n) {
    var out = [];
    if (!n || !n.actions)
        return out;
    var list = n.actions;
    for (var i = 0; i < list.length && out.length < Security.MAX_ACTIONS; i++) {
        var a = list[i];
        if (!a)
            continue;
        var id = String(a.identifier || a.id || "").slice(0, Security.MAX_ACTION_ID);
        var text = String(a.text || "").slice(0, Security.MAX_ACTION_LABEL);
        if (!id || id === "default" || id === "settings" || !text.trim())
            continue;
        out.push({ id: id, text: text });
    }
    return out;
}

function readProgress(hints) {
    if (!hints)
        return -1;
    var raw = hints["value"] !== undefined ? hints["value"] : hints["progress"];
    if (raw === undefined || raw === null || raw === "")
        return -1;
    var num = Number(raw);
    if (!isFinite(num))
        return -1;
    return Math.max(0, Math.min(100, Math.round(num)));
}

function snapshot(n, key, urgencyEnum) {
    var expire = Number(n.expireTimeout || 0);
    if (!isFinite(expire) || expire < 0)
        expire = 0;

    var img = Security.bounded(n.image, 256);
    var named = "";
    if (img.indexOf("image://icon/") === 0 && !/^image:\/\/icon\/(?:\/|file:)/i.test(img)) {
        named = img.substring("image://icon/".length);
        img = "";
    } else if (!QSIMAGE.test(img)) {
        img = Security.localImagePath(n.image);
    }

    var hints = n.hints || {};
    var raw = {
        app: Security.bounded(n.appName, Security.MAX_APP_NAME),
        summary: Security.bounded(n.summary, Security.MAX_SUMMARY),
        body: Security.bounded(n.body, Security.MAX_BODY)
    };
    var id = Markup.identify(raw);
    var found = Detect.scan(id.summary, id.body);

    var argv = Security.parseExecArgv(hints["doty-exec-argv"] !== undefined ? hints["doty-exec-argv"] : hints["omarchy-exec-argv"]);
    var execActions = Security.parseExecActions(hints["doty-actions"] !== undefined ? hints["doty-actions"] : hints["omarchy-actions"]);
    var glyph = hints["doty-glyph"] !== undefined ? hints["doty-glyph"] : hints["omarchy-glyph"];
    var sticky = hints["doty-sticky"] === true || hints["doty-sticky"] === 1 || hints["omarchy-sticky"] === true || hints["omarchy-sticky"] === 1;
    var progress = readProgress(hints);
    var senderActions = extractSenderActions(n);

    return normalise({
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
        inlineReplyPlaceholder: Security.bounded(n.inlineReplyPlaceholder || "Reply...", 128),
        progress: progress,
        app: raw.app,
        appIcon: Security.bounded(n.appIcon || named || n.desktopEntry, 256),
        summary: id.summary,
        body: id.body,
        rawBody: raw.body,
        source: id.source,
        code: found.code,
        codes: found.codes,
        link: found.link,
        image: img,
        urgency: typeof n.urgency === "number" ? n.urgency : (urgencyEnum ? urgencyEnum.Normal : 1),
        expireTimeout: expire,
        ts: Date.now() / 1000
    });
}

var ROLES = [
    "originalId", "senderPid", "execArgv", "execActions", "actionsJson", "glyph",
    "transient", "sticky", "hasInlineReply", "inlineReplyPlaceholder", "progress",
    "app", "appIcon", "summary", "body", "rawBody", "bodyRich", "bodyLine",
    "source", "groupKey", "image", "urgency", "expireTimeout", "duration", "ts",
    "code", "codes", "link"
];

function applyTo(model, index, row) {
    var current = model.get(index);
    for (var i = 0; i < ROLES.length; i++) {
        var role = ROLES[i];
        if (current[role] !== row[role])
            model.setProperty(index, role, row[role]);
    }
}

var DUPLICATE_ROLES = ["app", "source", "summary", "body", "execArgv", "execActions"];

function isDuplicate(row, shown) {
    if (!row || !shown || Math.abs(row.ts - shown.ts) > DUPLICATE_WINDOW)
        return false;
    for (var i = 0; i < DUPLICATE_ROLES.length; i++) {
        if (row[DUPLICATE_ROLES[i]] !== shown[DUPLICATE_ROLES[i]])
            return false;
    }
    return true;
}

var SHAPE = {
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
    restored: false
};

function normalise(row) {
    var out = {};
    for (var k in SHAPE) {
        var value = row ? row[k] : undefined;
        if (typeof SHAPE[k] === "string")
            out[k] = Security.bounded(value, Security.MAX_BODY);
        else if (typeof SHAPE[k] === "number")
            out[k] = typeof value === "number" && isFinite(value) ? value : SHAPE[k];
        else
            out[k] = value === true;
    }
    out.app = out.app.slice(0, Security.MAX_APP_NAME);
    out.summary = out.summary.slice(0, Security.MAX_SUMMARY);
    out.source = out.source.slice(0, Security.MAX_SOURCE);
    out.appIcon = /^[a-zA-Z0-9_.-]{1,256}$/.test(out.appIcon) ? out.appIcon : "";
    out.link = Security.safeHttpUrl(out.link);
    out.glyph = Security.safeGlyph(out.glyph);
    var argv = Security.parseExecArgv(out.execArgv);
    out.execArgv = argv ? JSON.stringify(argv) : "";
    var actions = Security.parseExecActions(out.execActions);
    out.execActions = actions ? JSON.stringify(actions) : "";
    if (out.progress < 0)
        out.progress = -1;
    else if (out.progress > 100)
        out.progress = 100;
    out.codes = out.codes ? out.codes.split(" ").slice(0, Security.MAX_CODES).join(" ") : "";
    out.image = QSIMAGE.test(out.image) ? out.image : Security.localImagePath(out.image);
    out.bodyRich = Markup.render(out.body);
    out.bodyLine = Markup.oneLine(out.body);
    out.groupKey = Markup.regroup(out);
    return out;
}

function restored(entry) {
    if (!entry || !entry.key)
        return null;
    var row = normalise(entry);
    var found = Detect.scan(row.summary, row.body);
    row.link = found.link;
    row = normalise(row);
    row.duration = row.urgency === 2 || row.sticky ? 0 : RESTORE_GRACE;
    row.restored = true;
    return row;
}

function redacted(row) {
    return !!String((row && row.code) || "");
}

function persistable(row) {
    if (!row || !row.key)
        return null;
    if (redacted(row)) {
        return {
            key: row.key,
            originalId: row.originalId || 0,
            app: row.app || "",
            appIcon: row.appIcon || "",
            source: row.source || "",
            summary: "Verification notification",
            body: "[redacted]",
            rawBody: "[redacted]",
            urgency: row.urgency || 1,
            ts: row.ts || (Date.now() / 1000)
        };
    }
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
        image: QSIMAGE.test(row.image || "") ? "" : (row.image || ""),
        urgency: row.urgency !== undefined ? row.urgency : 1,
        ts: row.ts || (Date.now() / 1000)
    };
}
