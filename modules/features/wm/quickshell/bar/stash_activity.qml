import QtQuick
import Quickshell
import Quickshell.Io

Scope {
    id: root

    property int count: 0
    readonly property alias entries: entries
    property int downloads: 0
    property int queue: 0
    property bool previews: false
    readonly property string executable: Quickshell.env("APOS_STASH_COMMAND") || "/run/current-system/sw/bin/wallpaper-stash"

    ListModel {
        id: entries
    }

    function accept(line) {
        try {
            const snapshot = JSON.parse(line);
            for (let index = 0; index < snapshot.items.length; index++) {
                const item = snapshot.items[index];
                let existing = index;
                while (existing < entries.count && entries.get(existing).key !== item.key)
                    existing++;
                if (existing < entries.count && existing !== index)
                    entries.move(existing, index, 1);
                const previous = existing < entries.count ? entries.get(index) : null;
                const card = {
                    key: item.key,
                    label: item.name,
                    stage: item.stage,
                    sectionName: item.downloading ? "Downloads" : "Processing queue",
                    received: item.received,
                    total: item.total ?? 0,
                    thumbnail: item.thumbnail || previous?.thumbnail || ""
                };
                if (previous)
                    entries.set(index, card);
                else
                    entries.insert(index, card);
            }
            if (entries.count > snapshot.items.length)
                entries.remove(snapshot.items.length, entries.count - snapshot.items.length);
            downloads = snapshot.downloads;
            queue = snapshot.queue;
            count = downloads + queue;
        } catch (error) {
            console.warn("Could not read Stash activity:", error);
        }
    }

    Process {
        id: watcher
        command: [root.executable, "activity", "watch"]
        running: true
        stdout: SplitParser {
            onRead: line => root.accept(line)
        }
        onExited: {
            root.downloads = 0;
            root.queue = 0;
            root.count = 0;
            entries.clear();
            restart.restart();
        }
    }

    Timer {
        id: restart
        interval: 15000
        onTriggered: watcher.running = true
    }

    Process {
        id: thumbnailWorker
        command: [root.executable, "activity", "thumbnails"]
    }

    Timer {
        interval: 850
        repeat: true
        running: root.previews && root.count > 0
        triggeredOnStart: true
        onTriggered: if (!thumbnailWorker.running)
            thumbnailWorker.running = true
    }
}
