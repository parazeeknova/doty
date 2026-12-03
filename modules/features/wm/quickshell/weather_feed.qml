pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io

Scope {
    id: feed

    property var current: null
    readonly property bool available: current !== null
    readonly property string glyph: filledGlyph(current)
    readonly property string temperature: available ? String(current.temperature) : ""

    function filledGlyph(entry) {
        if (!entry)
            return "";
        if (entry.description === "Showers")
            return "";
        switch (entry.glyph) {
        case "󰖨":
            return "󰖨";
        case "󰖕":
            return "";
        case "󰖐":
            return "";
        case "󰖑":
            return "";
        case "󰖗":
            return "";
        case "󰖘":
            return "";
        case "󰖓":
            return "";
        default:
            return entry.glyph ?? "";
        }
    }
    readonly property string summary: available ? current.location + " · " + current.description + " · " + temperature + "°C" : ""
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
