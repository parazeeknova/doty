import QtQuick

Canvas {
    id: icon

    required property int percent
    required property color ink
    implicitWidth: 14
    implicitHeight: 14
    width: implicitWidth
    height: implicitHeight

    onPercentChanged: requestPaint()
    onInkChanged: requestPaint()
    onPaint: {
        const ctx = getContext("2d");
        const radius = Math.min(width, height) / 2 - 1.5;
        const start = -Math.PI / 2;
        ctx.clearRect(0, 0, width, height);
        ctx.strokeStyle = ink;
        ctx.lineWidth = 1.5;
        ctx.lineCap = "round";
        ctx.globalAlpha = 0.28;
        ctx.beginPath();
        ctx.arc(width / 2, height / 2, radius, 0, 2 * Math.PI);
        ctx.stroke();
        ctx.globalAlpha = 1;
        ctx.beginPath();
        ctx.arc(width / 2, height / 2, radius, start, start + 2 * Math.PI * percent / 100);
        ctx.stroke();
    }
}
