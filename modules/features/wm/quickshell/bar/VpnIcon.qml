import QtQuick
import Quickshell.Io

Image {
    id: icon

    required property bool warp
    required property bool connected
    required property color accent

    source: {
        const svg = artwork.text();
        if (!svg)
            return "";
        const tintedSvg = svg.replace(/fill="(?:black|#[0-9a-f]{6})"/gi, 'fill="' + icon.accent + '"');
        return "data:image/svg+xml," + encodeURIComponent(tintedSvg);
    }
    width: warp ? 17 : 11
    height: warp ? 13 : 11
    sourceSize.width: width * 2
    sourceSize.height: height * 2
    fillMode: Image.PreserveAspectFit
    opacity: connected ? 1 : 0.5
    FileView {
        id: artwork
        path: Qt.resolvedUrl(icon.warp ? "icons/cloudflare.svg" : "icons/tailscale.svg")
        blockLoading: true
    }
}
