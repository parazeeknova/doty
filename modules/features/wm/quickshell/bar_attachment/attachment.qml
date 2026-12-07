import QtQuick
import Quickshell
import Quickshell.Io

FileView {
    id: state

    required property string screenName
    // Set by the bar. Readers use the last state published for their screen.
    property var barExpanded
    property bool expanded: false
    readonly property bool publisher: barExpanded !== undefined
    readonly property string runtime: Quickshell.env("XDG_RUNTIME_DIR")
    readonly property string session: Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE")

    path: runtime && session && screenName ? runtime + "/hypr/" + session + "/apos-bar-" + encodeURIComponent(screenName) : ""
    printErrors: false
    watchChanges: !publisher
    atomicWrites: true
    blockWrites: true

    function publish() {
        if (publisher && path)
            setText(barExpanded ? "expanded" : "closed");
    }

    Component.onCompleted: publish()
    onBarExpandedChanged: publish()
    onFileChanged: reload()
    onLoaded: expanded = text() === "expanded"
    onLoadFailed: expanded = false
}
