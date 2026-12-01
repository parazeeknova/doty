.pragma library
.import "Security.js" as Security

var ALLOWED = ["b", "i", "u", "s", "em", "strong"];
var ENTITIES = { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'", nbsp: " " };

function decodeOnce(text) {
    return String(text || "")
        .replace(/&#(\d{1,7});/g, function (_, n) {
            var code = parseInt(n, 10);
            return (code > 0 && code < 0x110000) ? String.fromCodePoint(code) : _;
        })
        .replace(/&#x([0-9a-f]{1,6});/gi, function (_, n) {
            var code = parseInt(n, 16);
            return (code > 0 && code < 0x110000) ? String.fromCodePoint(code) : _;
        })
        .replace(/&([a-z]+);/gi, function (whole, name) {
            var hit = ENTITIES[String(name).toLowerCase()];
            return hit === undefined ? whole : hit;
        });
}

function decodeEntities(text) {
    var out = Security.bounded(text, Security.MAX_BODY);
    for (var i = 0; i < 3; i++) {
        var once = decodeOnce(out);
        if (once === out)
            break;
        out = once;
    }
    return out;
}

function escapeAll(text) {
    return String(text || "")
        .replace(/&/g, "&amp;")
        .replace(/</g, "&lt;")
        .replace(/>/g, "&gt;");
}

function unescapeAllowed(text) {
    var out = text;
    for (var i = 0; i < ALLOWED.length; i++) {
        var tag = ALLOWED[i];
        out = out.replace(new RegExp("&lt;" + tag + "&gt;", "gi"), "<" + tag + ">");
        out = out.replace(new RegExp("&lt;/" + tag + "&gt;", "gi"), "</" + tag + ">");
    }
    out = out.replace(/&lt;br\s*\/?&gt;/gi, "<br/>");
    out = out.replace(/&lt;a\s+href=(?:&quot;|")([^"&]+)(?:&quot;|")[^&]*&gt;([\s\S]*?)&lt;\/a&gt;/gi,
        function (whole, href, label) {
            var safe = Security.safeExternalUrl(href);
            return safe ? '<a href="' + safe + '">' + label + "</a>" : label;
        });
    return out;
}

function hostname(value) {
    return Security.canonicalHostname(value);
}

function liftSource(body) {
    var text = Security.bounded(body, Security.MAX_BODY);
    var m = text.match(/^\s*<a\s+href="([^"]+)"[^>]*>([\s\S]*?)<\/a>\s*/i);
    if (!m)
        return { source: "", body: text };
    var host = Security.hostOf(m[1]);
    if (!host)
        return { source: "", body: text };
    var label = String(m[2]).trim();
    var looksLikeSource = label === host || /^[\w.-]+\.[a-z]{2,}$/i.test(label);
    if (!looksLikeSource)
        return { source: "", body: text };
    return { source: host, body: text.slice(m[0].length) };
}

function linkify(escaped) {
    return escaped.replace(/(https?:\/\/[^\s<]+)/g, function (url) {
        var safe = Security.safeHttpUrl(decodeEntities(url));
        return safe ? '<a href="' + safe.replace(/&/g, "&amp;") + '">' + url + "</a>" : url;
    });
}

function render(body) {
    var text = decodeEntities(body);
    var out = unescapeAllowed(escapeAll(text)).replace(/<(\/?)em>/gi, "<$1i>");
    if (!/<a\b/i.test(out))
        out = linkify(out);
    return out.replace(/\r?\n/g, "<br/>");
}

function oneLine(body) {
    var text = unescapeAllowed(escapeAll(decodeEntities(body)));
    return decodeOnce(text.replace(/<[^>]+>/g, " "))
        .replace(/\s+/g, " ")
        .trim();
}

var BROWSERS = /^(google chrome|chromium|brave|brave browser|brave origin|microsoft edge|vivaldi|opera|helium|firefox|zen|zen browser|librewolf)$/i;

function isBrowser(app) {
    return BROWSERS.test(String(app || "").trim());
}

function identify(row) {
    var app = String(row.app || "");
    var lifted = isBrowser(app) ? liftSource(row.body) : { source: "", body: Security.bounded(row.body, Security.MAX_BODY) };
    return {
        source: lifted.source || app,
        body: lifted.body,
        summary: row.summary
    };
}

function slug(text) {
    return String(text || "").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
}

function regroup(row) {
    var app = String(row.app || "");
    var source = String(row.source || "");
    if (app === "doty-notify" || app === "omarchy-action" || app === "notify-send")
        return "toast:" + String(row.key || "");
    if (isBrowser(app) && source && source !== app && hostname(source))
        return "web:" + hostname(source);
    return "app:" + slug(app || "system");
}
