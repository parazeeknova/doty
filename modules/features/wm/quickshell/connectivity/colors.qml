pragma Singleton

import QtQuick

Theme {
    readonly property color muted: shade(0.70)
    readonly property color line: shade(0.16)
    readonly property color highlight: shade(0.25)

    function shade(alpha: real): color {
        return Qt.rgba(accent.r, accent.g, accent.b, alpha);
    }
}
