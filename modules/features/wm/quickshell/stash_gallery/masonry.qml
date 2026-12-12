import QtQuick

Flickable {
    id: board

    required property Component card
    property bool horizontal: false
    readonly property real position: horizontal ? contentX : contentY
    readonly property real span: horizontal ? width : height
    readonly property real cross: horizontal ? height : width
    readonly property real maximumPosition: Math.max(0, extent - span)
    readonly property string scrollProperty: horizontal ? "contentX" : "contentY"
    readonly property int gap: 5
    property var records: []
    property var lanes: []
    property var ends: []
    property var active: ({})
    property var byKey: ({})
    property real extent: 0
    property real tile: 0
    signal nearEnd
    signal thumbnailRequested(string key)

    clip: true
    boundsBehavior: Flickable.StopAtBounds
    flickDeceleration: 2000
    flickableDirection: horizontal ? Flickable.HorizontalFlick : Flickable.VerticalFlick
    contentWidth: horizontal ? Math.max(width, extent) : width
    contentHeight: horizontal ? height : Math.max(height, extent)
    onContentXChanged: refresh()
    onContentYChanged: refresh()
    onCrossChanged: layoutTimer.restart()
    onSpanChanged: refresh()
    onHorizontalChanged: layoutTimer.restart()
    onDraggingChanged: if (dragging)
        wheelScroll.stop()

    function scrollWheel(event) {
        const pixels = horizontal ? (event.pixelDelta.x || event.pixelDelta.y) : event.pixelDelta.y;
        const steps = horizontal ? (event.angleDelta.x || event.angleDelta.y) : event.angleDelta.y;
        if (maximumPosition <= 0 || (!pixels && !steps))
            return false;

        const destination = wheelScroll.running && !pixels ? wheelScroll.to : position;
        wheelScroll.stop();
        cancelFlick();
        if (pixels) {
            board[scrollProperty] = Math.max(0, Math.min(maximumPosition, position - pixels * 1.5));
        } else {
            const distance = Math.max(110, Math.min(280, span * 0.24));
            wheelScroll.from = position;
            wheelScroll.to = Math.max(0, Math.min(maximumPosition, destination - steps / 120 * distance));
            wheelScroll.start();
        }
        return true;
    }

    NumberAnimation {
        id: wheelScroll
        target: board
        property: board.scrollProperty
        duration: 135
        easing.type: Easing.OutCubic
    }

    Timer {
        id: layoutTimer
        interval: 0
        onTriggered: board.relayout()
    }

    Timer {
        id: viewportTimer
        interval: 12
        onTriggered: board.updateViewport()
    }

    function refresh() {
        if (!viewportTimer.running)
            viewportTimer.start();
    }

    function clearCards() {
        for (const key of Object.keys(active))
            active[key].destroy();
        active = ({});
    }

    function replace(items, preservePosition) {
        const previous = preservePosition ? position : 0;
        let anchor = null;
        let offset = 0;
        if (previous > 0) {
            for (const key of Object.keys(active)) {
                const tile = active[key];
                const start = horizontal ? tile.x : tile.y;
                const end = start + (horizontal ? tile.width : tile.height);
                if (end > previous && start < previous + span && (anchor === null || Math.abs(previous - start) < Math.abs(offset))) {
                    anchor = key;
                    offset = previous - start;
                }
            }
        }
        records = items.slice();
        byKey = ({});
        for (const record of records)
            byKey[record.key] = record;
        relayout(preservePosition);
        let next = previous;
        if (anchor !== null) {
            for (const lane of lanes) {
                const entry = lane.find(item => item.record.key === anchor);
                if (entry) {
                    next = entry.start + offset;
                    break;
                }
            }
        }
        if (!preservePosition || next !== position || position > maximumPosition) {
            wheelScroll.stop();
            cancelFlick();
            board[scrollProperty] = Math.max(0, Math.min(maximumPosition, next));
        }
    }

    function setFavorite(identity, favorite) {
        for (const record of records) {
            if (record.favorite_key !== identity)
                continue;
            record.favorite = favorite;
            if (active[record.key])
                active[record.key].record = Object.assign({}, record);
        }
    }

    function removeCard(key, animate = true) {
        if (!byKey[key])
            return;
        const exiting = active[key];
        if (exiting) {
            delete active[key];
            if (animate)
                exiting.animateRemoval();
            else
                exiting.destroy();
        }
        replace(records.filter(record => record.key !== key), true);
    }

    function append(items) {
        const fresh = items.filter(record => !byKey[record.key]);
        records = records.concat(fresh);
        for (const record of fresh)
            byKey[record.key] = record;
        pack(fresh);
        refresh();
    }

    function relayout(keepCards) {
        if (!keepCards)
            clearCards();
        const count = 2;
        tile = Math.max(1, Math.floor((cross - gap * (count - 1)) / count));
        lanes = Array.from({
            length: count
        }, () => []);
        // Offset the lane origins so equal-aspect images still read as
        // independent columns or rows, rather than sharing a grid baseline.
        ends = Array.from({
            length: count
        }, (_, lane) => Math.round(tile * ([0, 0.23, 0.10, 0.32][lane % 4])));
        pack(records);
        refresh();
    }

    function pack(items) {
        const minSize = Math.min(92, tile);
        const maxSize = Math.max(minSize, Math.round(tile * 2.6));
        for (const record of items) {
            const lane = ends.indexOf(Math.min(...ends));
            if (lane < 0)
                break;
            const ratio = record.width > 0 && record.height > 0 ? record.width / record.height : 1;
            // The card fits the thumbnail cleanly while keeping extreme aspect
            // ratios large enough to display responsive action controls.
            const fitted = Math.round(tile * (horizontal ? ratio : 1 / ratio));
            const size = Math.min(maxSize, Math.max(minSize, fitted));
            lanes[lane].push({
                record: record,
                start: ends[lane],
                size: size
            });
            ends[lane] += size + gap;
        }
        extent = records.length ? Math.max(0, ...ends) - gap : 0;
    }

    function updateViewport() {
        const start = Math.max(0, position - 280);
        const stop = position + span + 280;
        const visible = ({});
        for (let lane = 0; lane < lanes.length; lane++) {
            const entries = lanes[lane];
            let low = 0;
            let high = entries.length;
            while (low < high) {
                const middle = (low + high) >> 1;
                if (entries[middle].start + entries[middle].size < start)
                    low = middle + 1;
                else
                    high = middle;
            }
            for (let index = low; index < entries.length && entries[index].start < stop; index++) {
                const entry = entries[index];
                const record = entry.record;
                visible[record.key] = true;
                const crossPosition = lane * (tile + gap);
                const existing = active[record.key];
                if (existing) {
                    if (existing.record !== record) {
                        existing.x = horizontal ? entry.start : crossPosition;
                        existing.y = horizontal ? crossPosition : entry.start;
                        existing.width = horizontal ? entry.size : tile;
                        existing.height = horizontal ? tile : entry.size;
                        existing.record = record;
                        existing.thumb = record.thumb;
                        if (existing.thumb == null)
                            thumbnailRequested(record.key);
                    }
                    continue;
                }
                active[record.key] = card.createObject(contentItem, {
                    x: horizontal ? entry.start : crossPosition,
                    y: horizontal ? crossPosition : entry.start,
                    width: horizontal ? entry.size : tile,
                    height: horizontal ? tile : entry.size,
                    record: record,
                    thumb: record.thumb
                });
                if (record.thumb === null || record.thumb === undefined)
                    thumbnailRequested(record.key);
            }
        }
        for (const key of Object.keys(active)) {
            if (!visible[key]) {
                active[key].destroy();
                delete active[key];
            }
        }
        if (position + span * 1.8 >= extent)
            nearEnd();
    }

    function acceptThumb(key, path) {
        const record = byKey[key];
        if (!record)
            return;
        record.thumb = path || "";
        if (active[key])
            active[key].thumb = record.thumb;
    }

    function distanceToViewportStart(key) {
        if (!active[key])
            return Number.POSITIVE_INFINITY;
        const card = active[key];
        return Math.abs((horizontal ? card.x : card.y) - position);
    }
}
