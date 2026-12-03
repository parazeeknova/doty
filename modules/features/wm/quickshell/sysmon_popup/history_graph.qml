pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

ColumnLayout {
    id: graph

    required property string label
    required property string unit
    required property color tone
    required property var theme
    required property var samples
    required property string metric
    required property real now
    required property real duration
    required property int sampleInterval
    property string detail: ""
    property bool temperature: false
    property bool rate: false

    readonly property string fontFamily: "FiraCode Nerd Font"
    readonly property var points: samples.filter(sample => Number.isFinite(sample[metric]))
    readonly property var range: {
        if (!points.length)
            return temperature ? [30, 60] : [0, rate ? 1024 : 100];

        const values = points.map(sample => sample[metric]);
        const peak = Math.max(...values);
        if (temperature) {
            const bottom = Math.floor((Math.min(...values) - 2) / 5) * 5;
            return [bottom, Math.max(bottom + 10, Math.ceil((peak + 2) / 5) * 5)];
        }
        if (rate)
            return [0, Math.max(1024, Math.pow(2, Math.ceil(Math.log2(Math.max(1, peak * 1.2)))))];
        const steps = [5, 10, 15, 20, 30, 40, 50, 75, 100];
        return [0, steps.find(step => peak * 1.25 <= step) ?? 100];
    }
    readonly property var selected: {
        if (!pointer.hovered || !points.length || chart.width <= 0)
            return null;
        const time = now - (1 - pointer.point.position.x / chart.width) * duration;
        const closest = points.reduce((closest, sample) => Math.abs(sample.time - time) < Math.abs(closest.time - time) ? sample : closest);
        return Math.abs(closest.time - time) <= sampleInterval / 2 ? closest : null;
    }
    readonly property var reading: {
        const latest = samples[samples.length - 1];
        return selected ?? (Number.isFinite(latest?.[metric]) ? latest : null);
    }

    function format(value) {
        if (!rate)
            return Math.round(value) + unit;
        if (value < 1024)
            return Math.round(value) + " B/s";
        if (value >= 1048576)
            return (value / 1048576).toFixed(value >= 10485760 ? 0 : 1) + " MiB/s";
        return (value / 1024).toFixed(value >= 10240 ? 0 : 1) + " KiB/s";
    }

    spacing: 1

    RowLayout {
        Layout.fillWidth: true
        spacing: 5

        Text {
            text: graph.label
            color: graph.tone
            font.family: graph.fontFamily
            font.pixelSize: 10
        }

        Text {
            text: graph.reading ? graph.format(graph.reading[graph.metric]) : "—"
            color: graph.tone
            font.family: graph.fontFamily
            font.pixelSize: 12
            font.bold: true
        }

        Text {
            Layout.fillWidth: true
            text: graph.selected ? Math.max(0, Math.round((graph.now - graph.selected.time) / 1000)) + "s ago" : graph.detail
            elide: Text.ElideRight
            color: Qt.alpha(graph.tone, 0.82)
            font.family: graph.fontFamily
            font.pixelSize: 9
        }
    }

    Item {
        id: plot
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumHeight: 16

        Canvas {
            id: chart
            anchors.fill: parent
            anchors.rightMargin: 2

            readonly property var points: graph.points
            readonly property var range: graph.range
            readonly property var selected: graph.selected
            readonly property color ink: graph.tone
            readonly property color surface: graph.theme.bg_dark
            readonly property real now: graph.now
            readonly property real duration: graph.duration

            onPointsChanged: requestPaint()
            onRangeChanged: requestPaint()
            onSelectedChanged: requestPaint()
            onInkChanged: requestPaint()
            onSurfaceChanged: requestPaint()
            onNowChanged: requestPaint()
            onDurationChanged: requestPaint()
            onWidthChanged: requestPaint()
            onHeightChanged: requestPaint()

            HoverHandler {
                id: pointer
            }

            function point(sample) {
                const [lo, hi] = range;
                return {
                    x: Math.max(0, Math.min(1, 1 - (now - sample.time) / duration)) * width,
                    y: height - 4 - Math.max(0, Math.min(1, (sample[graph.metric] - lo) / (hi - lo))) * (height - 8)
                };
            }

            function trace(ctx, path) {
                ctx.beginPath();
                ctx.moveTo(path[0].x, path[0].y);
                for (let i = 1; i < path.length; i++) {
                    const a = path[i - 1], b = path[i], mid = (a.x + b.x) / 2;
                    ctx.bezierCurveTo(mid, a.y, mid, b.y, b.x, b.y);
                }
            }

            onPaint: {
                const ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);
                const baseline = height - 1;
                ctx.beginPath();
                ctx.moveTo(0, baseline);
                ctx.lineTo(width, baseline);
                ctx.lineWidth = 1;
                ctx.strokeStyle = Qt.alpha(ink, 0.23);
                ctx.stroke();

                if (!points.length || width <= 0 || height <= 8)
                    return;
                const path = points.map(sample => point(sample));
                const last = path[path.length - 1];
                if (path.length > 1) {
                    trace(ctx, path);
                    ctx.lineTo(last.x, baseline);
                    ctx.lineTo(path[0].x, baseline);
                    ctx.closePath();
                    const gradient = ctx.createLinearGradient(0, 0, 0, height);
                    gradient.addColorStop(0, Qt.alpha(ink, 0.19));
                    gradient.addColorStop(1, Qt.alpha(ink, 0.025));
                    ctx.fillStyle = gradient;
                    ctx.fill();

                    trace(ctx, path);
                    ctx.lineWidth = 1.7;
                    ctx.strokeStyle = ink;
                    ctx.stroke();
                }

                const marker = selected ? point(selected) : last;
                if (selected) {
                    ctx.beginPath();
                    ctx.moveTo(marker.x, 0);
                    ctx.lineTo(marker.x, height);
                    ctx.lineWidth = 1;
                    ctx.strokeStyle = Qt.alpha(ink, 0.55);
                    ctx.stroke();
                }
                ctx.beginPath();
                ctx.arc(Math.min(width - 3, Math.max(3, marker.x)), marker.y, 3, 0, 2 * Math.PI);
                ctx.fillStyle = ink;
                ctx.fill();
                ctx.lineWidth = 1;
                ctx.strokeStyle = surface;
                ctx.stroke();
            }
        }

        Text {
            anchors.left: parent.left
            text: graph.reading ? (graph.temperature ? graph.range[0] + "–" : "") + graph.format(graph.range[1]) : ""
            color: Qt.alpha(graph.tone, 0.72)
            font.family: graph.fontFamily
            font.pixelSize: 8
        }
    }
}
