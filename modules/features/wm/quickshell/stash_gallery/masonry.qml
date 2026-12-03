import QtQuick
import QtQuick.Controls.Basic

Flickable {
    id: board

    required property Component card
    property bool horizontal: false
    readonly property real position: horizontal ? contentX : contentY
    readonly property real span: horizontal ? width : height
    readonly property real cross: horizontal ? height : width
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
    flickableDirection: horizontal ? Flickable.HorizontalFlick : Flickable.VerticalFlick
    contentWidth: horizontal ? Math.max(width, extent) : width
    contentHeight: horizontal ? height : Math.max(height, extent)
    onContentXChanged: refresh()
    onContentYChanged: refresh()
    onCrossChanged: layoutTimer.restart()
    onSpanChanged: refresh()
    onHorizontalChanged: layoutTimer.restart()

    ScrollBar.vertical: ScrollBar {
        policy: board.horizontal ? ScrollBar.AlwaysOff : ScrollBar.AsNeeded
    }
    ScrollBar.horizontal: ScrollBar {
        policy: board.horizontal ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
    }

    WheelHandler {
        enabled: board.horizontal
        target: null
        onWheel: event => {
            if (event.angleDelta.y === 0 || event.angleDelta.x !== 0)
                return;
            const multiplier = event.pixelDelta.y ? 1 : 0.55;
            const delta = event.pixelDelta.y || event.angleDelta.y;
            board.contentX = Math.max(0, Math.min(board.contentWidth - board.width, board.contentX - multiplier * delta));
            event.accepted = true;
        }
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

    function replace(items) {
        records = items.slice();
        byKey = ({});
        for (const record of records)
            byKey[record.key] = record;
        contentX = 0;
        contentY = 0;
        relayout();
    }

    function remove(key) {
        records = records.filter(record => record.key !== key);
        delete byKey[key];
        relayout();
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

    function append(items) {
        records = records.concat(items);
        for (const record of items)
            byKey[record.key] = record;
        pack(items);
        refresh();
    }

    function relayout() {
        clearCards();
        const count = Math.max(1, Math.floor((cross + gap) / (horizontal ? 99 : 139)));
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
        for (const record of items) {
            const lane = ends.indexOf(Math.min(...ends));
            if (lane < 0)
                break;
            const ratio = record.width > 0 && record.height > 0 ? record.width / record.height : 1;
            // Crop the extreme panoramas and portraits while keeping the main
            // image proportions visible in the masonry.
            const size = Math.round(tile * Math.max(0.50, Math.min(horizontal ? 2.25 : 1.75, horizontal ? ratio : 1 / ratio)));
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
        const start = Math.max(0, position - 150);
        const stop = position + span + 150;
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
                if (active[record.key])
                    continue;
                const crossPosition = lane * (tile + gap);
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
        if (position + span * 1.7 >= extent)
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
