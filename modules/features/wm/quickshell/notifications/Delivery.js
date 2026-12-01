.pragma library
.import "Security.js" as Security

var CRITICAL = 2;

function bypassesQuiet(row) {
    var app = String((row && row.app) || "");
    if (app === "doty-notify" || app === "omarchy-action")
        return true;
    return app === "notify-send" && Number(row.urgency) === CRITICAL;
}

function deeds(row, senderActions) {
    var out = [];
    var codes = String((row && (row.codes || row.code)) || "").split(" ");
    for (var c = 0; c < codes.length; c++) {
        if (codes[c])
            out.push({ kind: "code", value: codes[c], label: "Copy " + codes[c] });
    }
    var exec = Security.parseExecActions(row && row.execActions) || [];
    for (var e = 0; e < exec.length; e++) {
        out.push({ kind: "exec", value: e, label: exec[e].label });
    }
    var actions = senderActions || [];
    for (var i = 0; i < actions.length; i++) {
        out.push({ kind: "action", value: String(actions[i].id), label: String(actions[i].text || actions[i].label || "") });
    }
    return out;
}

function isEphemeral(row) {
    if (row && row.transient === true)
        return true;
    var app = String((row && row.app) || "");
    return app === "notify-send" || app === "doty-notify" || app === "omarchy-action";
}

function quietReason(row, doNotDisturb, fullscreen) {
    if (!doNotDisturb && !fullscreen)
        return "";
    if (bypassesQuiet(row))
        return "";
    if (String((row && row.code) || ""))
        return "";
    return doNotDisturb ? "silenced" : "fullscreen";
}

function summaryStartsWithGlyph(summary) {
    var text = String(summary || "").replace(/^\s+/, "");
    if (!text)
        return false;
    var offset = 1;
    var first = text.charCodeAt(0);
    if (first >= 0xd800 && first <= 0xdbff && text.length > 1)
        offset = 2;
    var spaces = 0;
    while (offset < text.length && text.charAt(offset) === " ") {
        spaces++;
        offset++;
    }
    return spaces >= 2;
}
