import QtQuick
import Quickshell
import Quickshell.Io

Scope {
    id: root

    readonly property string stateHome: {
        const configured = Quickshell.env("XDG_STATE_HOME");
        return configured && configured.startsWith("/") ? configured : Quickshell.env("HOME") + "/.local/state";
    }
    readonly property string directory: stateHome + "/apos/update"
    property var record: ({})
    property string bootId: ""
    property string liveStart: ""
    readonly property bool running: record.result === "running" && bootId !== "" && record.boot === bootId && liveStart !== "" && record.start === liveStart
    readonly property string phase: record.phase || "Updating"
    readonly property int percent: Math.max(0, Math.min(100, Number(record.percent) || 0))

    function readRecord(text: string): void {
        const next = {};
        for (const line of text.split("\n")) {
            const separator = line.indexOf("=");
            if (separator > 0)
                next[line.slice(0, separator)] = line.slice(separator + 1);
        }
        if (next.pid !== record.pid)
            liveStart = "";
        record = next;
        if (next.result === "running" && processFile.path !== "")
            processFile.reload();
    }

    function toggleTranscript(): void {
        const repo = Quickshell.env("APOS_DOTFILES_DIR") || Quickshell.env("HOME") + "/apostrophe";
        Quickshell.execDetached([repo + "/modules/scripts/apos-update-terminal", "toggle", "logs"]);
    }

    FileView {
        id: updateFile
        path: root.directory + "/status"
        watchChanges: true
        printErrors: false
        onLoaded: root.readRecord(text())
        onLoadFailed: root.record = ({})
        onFileChanged: reload()
    }

    FileView {
        path: "/proc/sys/kernel/random/boot_id"
        printErrors: false
        onLoaded: root.bootId = text().trim()
    }

    FileView {
        id: processFile
        path: root.record.result === "running" && /^[1-9][0-9]*$/.test(root.record.pid || "") ? "/proc/" + root.record.pid + "/stat" : ""
        printErrors: false
        onLoaded: {
            const stat = text();
            const fields = stat.slice(stat.lastIndexOf(")") + 1).trim().split(/\s+/);
            root.liveStart = fields[0] === "Z" ? "" : fields[19] || "";
        }
        onLoadFailed: root.liveStart = ""
    }

    // Catch the first creation of the status file and clear a stale process
    // marker if the updater was interrupted before writing its final status.
    Timer {
        interval: 2000
        running: true
        repeat: true
        onTriggered: updateFile.reload()
    }
}
