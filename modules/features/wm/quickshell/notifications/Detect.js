.pragma library
.import "Security.js" as Security

var CODE_WORDS = /\b(code|otp|one[\s-]?time|verification|verify|passcode|pin|2fa|two[\s-]factor|security key|confirm(?:ation)?)\b/i;
var CODE_SHAPE = /(?:^|[^\w-])((?:[A-Za-z]-)?\d{2,4}[\s-]\d{2,5}|(?:[A-Za-z]-)?\d{4,8})(?![\w-])/g;
var CODE_ALNUM = /(?:^|[^\w-])([A-Z0-9]{5,8})(?![\w-])/g;
var NEAR_BEFORE = 24;
var NEAR_AFTER = 72;

function isProductName(t, at, word) {
    if (String(word).toLowerCase() !== "code")
        return false;
    if (word[0] !== word[0].toUpperCase())
        return false;
    var before = t.slice(Math.max(0, at - 20), at).match(/([A-Za-z][\w.]*)\s+$/);
    if (!before || !/^([A-Z][a-z]+|[A-Z]{2,})$/.test(before[1]))
        return false;
    return !CODE_WORDS.test(before[1]);
}

function windows(t) {
    var out = [];
    var m;
    var re = new RegExp(CODE_WORDS.source, "gi");
    while ((m = re.exec(t)) !== null) {
        if (!isProductName(t, m.index, m[0]))
            out.push([Math.max(0, m.index - NEAR_BEFORE), m.index + m[0].length + NEAR_AFTER]);
        if (re.lastIndex === m.index)
            re.lastIndex++;
    }
    return out.slice(0, Security.MAX_CODES);
}

function harvest(t, spans, re, seen, out, keep) {
    var m;
    re.lastIndex = 0;
    while ((m = re.exec(t)) !== null) {
        var at = m.index + m[0].length - m[1].length;
        if (!spans.some(function (s) { return at >= s[0] && at < s[1]; }))
            continue;
        var value = keep(m[1]);
        if (!value || seen[value])
            continue;
        seen[value] = true;
        out.push(value);
    }
}

function codes(text) {
    var t = Security.bounded(text, Security.MAX_BODY);
    var spans = windows(t);
    if (!spans.length)
        return [];

    var out = [];
    var seen = {};
    harvest(t, spans, CODE_SHAPE, seen, out, function (raw) {
        var value = raw.replace(/^[A-Za-z]-/, "").replace(/[\s-]/g, "");
        if (value.length < 4 || value.length > 8)
            return "";
        if (/^(19|20)\d\d$/.test(value))
            return "";
        return value;
    });
    if (out.length)
        return out.slice(0, Security.MAX_CODES);

    harvest(t, spans, CODE_ALNUM, seen, out, function (raw) {
        return (/\d/.test(raw) && /[A-Z]/.test(raw)) ? raw : "";
    });
    return out.slice(0, Security.MAX_CODES);
}

function links(text) {
    var out = [];
    var seen = {};
    var m;
    var re = /(https?:\/\/[^\s<>"']+)/g;
    while ((m = re.exec(Security.bounded(text, Security.MAX_BODY))) !== null) {
        var url = Security.safeHttpUrl(m[1].replace(/[.,;:!?)\]}'"]+$/, ""));
        if (!url || seen[url])
            continue;
        seen[url] = true;
        out.push(url);
    }
    return out.slice(0, Security.MAX_CODES);
}

function scan(summary, body) {
    var text = String(summary || "") + "\n" + String(body || "");
    var code = codes(text);
    var link = links(text);
    return {
        code: code.length ? code[0] : "",
        codes: code.join(" "),
        link: link.length ? link[0] : ""
    };
}
