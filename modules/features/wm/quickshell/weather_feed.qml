pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

Scope {
    id: feed

    property var current: null
    readonly property bool available: current !== null
    readonly property string glyph: current?.glyph ?? ""
    readonly property string temperature: available ? current.temperature + "°" : ""
    readonly property string summary: available ? current.location + " · " + current.description + " · " + temperature + "C" : ""
    readonly property string tooltip: summary ? summary + " · Open-Meteo" : ""
    readonly property string config: Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config"

    Component.onCompleted: forecast.running = true

    Timer {
        interval: 15 * 60 * 1000
        running: true
        repeat: true
        onTriggered: forecast.running = true
    }

    Process {
        id: forecast
        command: [feed.config + "/quickshell/world_clock_popup/world_clock", "--local-weather"]

        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const result = JSON.parse(text);
                    feed.current = result && Number.isFinite(result.temperature) ? result : null;
                } catch (error) {
                    console.warn("Could not decode local weather", error);
                }
            }
        }
    }
}
