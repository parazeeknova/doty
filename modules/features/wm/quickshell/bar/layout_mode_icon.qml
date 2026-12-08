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
            // Left master pane
            ctx.fillStyle = ink;
            ctx.fillRect(1, 2, 6, 1);
            ctx.fillRect(1, 11, 6, 1);
            ctx.fillRect(1, 3, 1, 8);
            ctx.fillRect(6, 3, 1, 8);
            ctx.fillStyle = Qt.alpha(ink, 0.24);
            ctx.fillRect(2, 3, 4, 8);

            // Top-right stacked pane
            ctx.fillStyle = ink;
            ctx.fillRect(8, 2, 5, 1);
            ctx.fillRect(8, 5, 5, 1);
            ctx.fillRect(8, 3, 1, 2);
            ctx.fillRect(12, 3, 1, 2);
            ctx.fillStyle = Qt.alpha(ink, 0.12);
            ctx.fillRect(9, 3, 3, 2);

            // Bottom-right stacked pane
            ctx.fillStyle = ink;
            ctx.fillRect(8, 8, 5, 1);
            ctx.fillRect(8, 11, 5, 1);
            ctx.fillRect(8, 9, 1, 2);
            ctx.fillRect(12, 9, 1, 2);
            ctx.fillStyle = Qt.alpha(ink, 0.12);
            ctx.fillRect(9, 9, 3, 2);
        }
    }
}
