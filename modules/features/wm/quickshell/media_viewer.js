.pragma library

function sizeForImage(width, height, screenObj) {
    var scrW = (screenObj && screenObj.width > 0) ? screenObj.width : 1920;
    var scrH = (screenObj && screenObj.height > 0) ? screenObj.height : 1080;
    var maxW = Math.round(scrW * 0.80);
    var maxH = Math.round(scrH * 0.82);
    var w = Number(width || 0);
    var h = Number(height || 0);
    if (w <= 0 || h <= 0) {
        return {
            "width": Math.round(scrW * 0.65),
            "height": Math.round(scrH * 0.65)
        };
    }

    var down = Math.min(1.0, maxW / w, maxH / h);
    var outW = w * down;
    var outH = h * down;

    var targetLongEdge = Math.min(520, maxW, maxH);
    if (Math.max(outW, outH) < targetLongEdge) {
        var up = Math.min(targetLongEdge / Math.max(outW, outH), maxW / outW, maxH / outH);
        outW *= up;
        outH *= up;
    }

    var minEdge = 160;
    outW = Math.max(Math.min(maxW, minEdge), Math.min(maxW, Math.round(outW)));
    outH = Math.max(Math.min(maxH, minEdge), Math.min(maxH, Math.round(outH)));

    return {
        "width": outW,
        "height": outH
    };
}

function commandFor(path, width, height, screenObj, recording) {
    var dims = sizeForImage(width, height, screenObj);
    var appId = "media-preview-" + dims.width + "x" + dims.height + "-" + Date.now().toString(36);
    var quotedPath = "'" + String(path).replace(/'/g, "'\\''") + "'";
    var progCmd = recording ? ("mpv --wayland-app-id=" + appId + " --loop " + quotedPath) : ("imv -i " + appId + " -W " + dims.width + " -H " + dims.height + " " + quotedPath);
    var luaDispatch = "hl.dsp.exec_cmd(" + JSON.stringify(progCmd) + ", { float = true, size = { " + dims.width + ", " + dims.height + " }, center = true })";
    var resizeDispatch = "hl.dsp.window.resize({ x = " + dims.width + ", y = " + dims.height + ", relative = false, window = \"class:^" + appId + "$\" })";
    var centerDispatch = "hl.dsp.window.center({ window = \"class:^" + appId + "$\" })";
    return ["sh", "-c", "hyprctl dispatch \"$1\" >/dev/null && for _ in $(seq 1 25); do sleep 0.04; if hyprctl clients -j | grep -Fq \"\\\"class\\\": \\\"$2\\\"\"; then hyprctl dispatch \"$3\" >/dev/null; hyprctl dispatch \"$4\" >/dev/null; break; fi; done", "media-viewer", luaDispatch, appId, resizeDispatch, centerDispatch];
}
