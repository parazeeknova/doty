import QtQuick
import QtQuick.Effects

Image {
    id: icon

    required property bool warp
    required property bool connected
    required property color accent

    source: warp ? "icons/cloudflare.svg" : "icons/tailscale.svg"
    width: warp ? 15 : 11
    height: 11
    sourceSize.width: width * 2
    sourceSize.height: height * 2
    fillMode: Image.PreserveAspectFit
    opacity: connected ? 1 : 0.5
    layer.enabled: true
    layer.effect: MultiEffect {
        colorization: 1
        colorizationColor: icon.accent
    }
}
