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
        if (floating) {
            // Back floating window (top-right, partially behind front window)
            ctx.fillStyle = Qt.alpha(ink, 0.55);
            ctx.fillRect(5, 1, 8, 2); // back titlebar
            ctx.fillRect(12, 3, 1, 5); // back right edge
            ctx.fillRect(10, 8, 3, 1); // back bottom-right edge
            ctx.fillRect(5, 3, 1, 2); // back left stub above front window
            ctx.fillStyle = Qt.alpha(ink, 0.10);
            ctx.fillRect(6, 3, 6, 2);
            ctx.fillRect(10, 5, 2, 3);

            // Front floating window (bottom-left, prominent titlebar)
            ctx.fillStyle = ink;
            ctx.fillRect(1, 5, 9, 2); // front titlebar
            ctx.fillRect(1, 7, 1, 5); // left edge
            ctx.fillRect(9, 7, 1, 5); // right edge
            ctx.fillRect(1, 12, 9, 1); // bottom edge
            ctx.fillStyle = Qt.alpha(ink, 0.22);
            ctx.fillRect(2, 7, 7, 5); // body tint
        } else {
            // Left master pane (6x14 with 1px stroke + 0.28 tint)
            ctx.fillStyle = ink;
            ctx.fillRect(0, 0, 6, 1);
            ctx.fillRect(0, 13, 6, 1);
            ctx.fillRect(0, 1, 1, 12);
            ctx.fillRect(5, 1, 1, 12);
            ctx.fillStyle = Qt.alpha(ink, 0.28);
            ctx.fillRect(1, 1, 4, 12);

            // Top-right stacked pane (6x6, 2px gap)
            ctx.fillStyle = ink;
            ctx.fillRect(8, 0, 6, 1);
            ctx.fillRect(8, 5, 6, 1);
            ctx.fillRect(8, 1, 1, 4);
            ctx.fillRect(13, 1, 1, 4);

            // Bottom-right stacked pane (6x6, 2px gap)
            ctx.fillStyle = ink;
            ctx.fillRect(8, 8, 6, 1);
            ctx.fillRect(8, 13, 6, 1);
            ctx.fillRect(8, 9, 1, 4);
            ctx.fillRect(13, 9, 1, 4);
        }
    }
}
