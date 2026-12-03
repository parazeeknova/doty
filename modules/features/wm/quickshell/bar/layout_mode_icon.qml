import QtQuick

Canvas {
    id: icon

    required property bool floating
    required property color ink

    implicitWidth: 14
    implicitHeight: 14
    smooth: false
    antialiasing: false

    onFloatingChanged: requestPaint()
    onInkChanged: requestPaint()
    onAvailableChanged: if (available)
        requestPaint()

    onPaint: {
        const ctx = getContext("2d");
        ctx.clearRect(0, 0, width, height);
        ctx.fillStyle = ink;
        if (floating) {
            ctx.fillRect(4, 1, 9, 1);
            ctx.fillRect(4, 2, 1, 2);
            ctx.fillRect(12, 2, 1, 7);
            ctx.fillRect(11, 9, 2, 1);
            ctx.fillRect(1, 4, 10, 1);
            ctx.fillRect(1, 5, 1, 7);
            ctx.fillRect(10, 5, 1, 7);
            ctx.fillRect(1, 12, 10, 1);
            ctx.fillStyle = Qt.alpha(ink, 0.17);
            ctx.fillRect(2, 5, 8, 2);
        } else {
            ctx.fillRect(1, 2, 12, 1);
            ctx.fillRect(1, 3, 1, 8);
            ctx.fillRect(12, 3, 1, 8);
            ctx.fillRect(1, 11, 12, 1);
            ctx.fillRect(6, 3, 1, 8);
            ctx.fillRect(7, 7, 5, 1);
            ctx.fillStyle = Qt.alpha(ink, 0.16);
            ctx.fillRect(2, 3, 4, 8);
        }
    }
}
