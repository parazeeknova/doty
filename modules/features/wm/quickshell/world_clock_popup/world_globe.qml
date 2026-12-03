import QtQuick

Canvas {
    id: map

    required property var frame
    required property string selected
    required property color accent
    required property color ocean
    property bool interactive: true
    property bool miniature: false
    property real longitude: 10
    property real latitude: 22
    signal chosen(string zone)
    signal viewChanged(real longitude, real latitude)

    onFrameChanged: requestPaint()
    onSelectedChanged: requestPaint()
    onAccentChanged: requestPaint()
    onOceanChanged: requestPaint()
    onWidthChanged: requestPaint()
    onHeightChanged: requestPaint()
    onAvailableChanged: if (available)
        requestPaint()
    onLongitudeChanged: if (!updateView.running)
        updateView.start()
    onLatitudeChanged: if (!updateView.running)
        updateView.start()

    ParallelAnimation {
        id: turn
        NumberAnimation {
            id: turnLongitude
            target: map
            property: "longitude"
            duration: 260
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            id: turnLatitude
            target: map
            property: "latitude"
            duration: 260
            easing.type: Easing.OutCubic
        }
    }

    Timer {
        id: updateView
        interval: 16
        onTriggered: map.viewChanged(map.longitude, map.latitude)
    }

    function centerOn(city, immediately) {
        if (!city.coordinates)
            return;
        turn.stop();
        const shift = ((city.coordinates[1] - longitude) % 360 + 540) % 360 - 180;
        const tilt = Math.max(-75, Math.min(75, city.coordinates[0]));
        if (immediately) {
            longitude += shift;
            latitude = tilt;
        } else {
            turnLongitude.from = longitude;
            turnLongitude.to = longitude + shift;
            turnLatitude.from = latitude;
            turnLatitude.to = tilt;
            turn.start();
        }
    }

    function drawPaths(ctx, paths, tone, lineWidth) {
        ctx.beginPath();
        for (const path of paths) {
            ctx.moveTo(path[0][0], path[0][1]);
            for (let i = 1; i < path.length; i++)
                ctx.lineTo(path[i][0], path[i][1]);
        }
        ctx.strokeStyle = tone;
        ctx.lineWidth = lineWidth;
        ctx.stroke();
    }

    onPaint: {
        const ctx = getContext("2d");
        ctx.reset();
        ctx.clearRect(0, 0, width, height);
        ctx.scale(width / 128, height / 128);
        ctx.beginPath();
        ctx.arc(64, 64, 60, 0, 2 * Math.PI);
        ctx.fillStyle = miniature ? Qt.tint(ocean, Qt.alpha(accent, 0.16)) : ocean;
        ctx.fill();
        ctx.strokeStyle = Qt.alpha(accent, 0.60);
        ctx.stroke();

        if (!frame)
            return;
        ctx.save();
        ctx.beginPath();
        ctx.arc(64, 64, 60, 0, 2 * Math.PI);
        ctx.clip();
        if (miniature) {
            drawPaths(ctx, frame.grid, Qt.alpha(accent, 0.27), 2.3);
            ctx.beginPath();
            for (const path of frame.silhouette ?? []) {
                ctx.moveTo(path[0][0], path[0][1]);
                for (let i = 1; i < path.length; i++)
                    ctx.lineTo(path[i][0], path[i][1]);
                ctx.closePath();
            }
            ctx.fillStyle = accent;
            ctx.fill();
            ctx.restore();
            ctx.beginPath();
            ctx.arc(64, 64, 60, 0, 2 * Math.PI);
            ctx.lineWidth = 4.5;
            ctx.strokeStyle = accent;
            ctx.stroke();
            return;
        }
        drawPaths(ctx, frame.grid, Qt.alpha(accent, 0.14), 0.68);
        drawPaths(ctx, frame.land, Qt.alpha(accent, 0.76), 0.86);
        for (const marker of frame.markers) {
            ctx.beginPath();
            ctx.arc(marker.point[0], marker.point[1], marker.zone === selected ? 3.4 : 2.2, 0, 2 * Math.PI);
            ctx.fillStyle = accent;
            ctx.fill();
            ctx.strokeStyle = ocean;
            ctx.lineWidth = 1;
            ctx.stroke();
        }
        ctx.restore();
    }

    MouseArea {
        id: pointer
        enabled: map.interactive
        anchors.fill: parent
        cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
        property point previous
        property bool moved: false

        onPressed: mouse => {
            turn.stop();
            previous = Qt.point(mouse.x, mouse.y);
            moved = false;
        }
        onPositionChanged: mouse => {
            if (!pressed)
                return;
            if (!moved && Math.hypot(mouse.x - previous.x, mouse.y - previous.y) < 3)
                return;
            moved = true;
            map.longitude -= (mouse.x - previous.x) * 1.55;
            map.latitude = Math.max(-75, Math.min(75, map.latitude + (mouse.y - previous.y) * 1.3));
            previous = Qt.point(mouse.x, mouse.y);
        }
        onClicked: mouse => {
            if (moved)
                return;
            for (const marker of map.frame?.markers ?? []) {
                if (Math.hypot(marker.point[0] * width / 128 - mouse.x, marker.point[1] * height / 128 - mouse.y) < 7) {
                    map.chosen(marker.zone);
                    break;
                }
            }
        }
    }
}
