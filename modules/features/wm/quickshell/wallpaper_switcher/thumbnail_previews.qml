pragma ComponentBehavior: Bound

import QtQuick
import Quickshell.Io

Item {
    id: previews

    required property string helper
    required property string thumbnail
    required property int strength
    required property var palettes

    readonly property string revision: JSON.stringify([thumbnail, strength])
    property var results: ({})
    property var pending: []

    function pathFor(palette) {
        return palette === "vanilla" || strength === 0 ? thumbnail : (results[palette] || "");
    }

    function dispatch(worker) {
        if (worker.running || pending.length === 0)
            return;
        const palette = pending.shift();
        worker.palette = palette;
        worker.revision = revision;
        worker.command = [helper, "--grade-preview", thumbnail, "--style", palette, String(strength)];
        worker.running = true;
    }

    onRevisionChanged: {
        results = ({});
        pending = [];
        debounce.restart();
    }
    onPalettesChanged: {
        pending = [];
        debounce.restart();
    }

    Timer {
        id: debounce

        interval: 110
        onTriggered: {
            if (previews.thumbnail === "" || previews.strength === 0)
                return;
            const inFlight = [first, second].filter(worker => worker.running && worker.revision === previews.revision).map(worker => worker.palette);
            previews.pending = [...new Set(previews.palettes)].filter(palette => palette !== "vanilla" && !(palette in previews.results) && !inFlight.includes(palette));
            previews.dispatch(first);
            previews.dispatch(second);
        }
    }

    component Worker: Process {
        id: worker

        property string palette
        property string revision
        stdout: StdioCollector {
            id: output
        }
        onExited: (code, status) => {
            if (revision === previews.revision) {
                const path = code === 0 && status === 0 ? output.text.trim() : "";
                previews.results = Object.assign({}, previews.results, {
                    [palette]: path
                });
            }
            previews.dispatch(worker);
        }
    }

    Worker {
        id: first
    }

    Worker {
        id: second
    }
}
