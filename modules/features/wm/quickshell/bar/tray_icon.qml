pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects

Image {
    id: icon

    required property var trayItem
    required property color accent

    readonly property string artworkFile: {
        switch (trayItem?.id) {
        case "apos-whatsapp":
            return "icons/whatsapp.svg";
        case "apos-youtube-music":
            return "icons/youtube-music.svg";
        default:
            return "";
        }
    }

    source: artworkFile ? Qt.resolvedUrl(artworkFile) : (trayItem?.icon ?? "")
    sourceSize: Qt.size(width * 2, height * 2)
    fillMode: Image.PreserveAspectFit
    smooth: true
    layer.enabled: status === Image.Ready
    layer.effect: MultiEffect {
        // Flatten the source to white while preserving its alpha.
        contrast: -1
        brightness: 0.5
        colorization: 1
        colorizationColor: icon.accent
    }
}
