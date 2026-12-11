import QtQuick

// Shelf bookend: a cream block on the plank at the end of a run, with
// only the top-left corner rounded (arc radius = block width), per the
// gloss reference. Drawn 24 wide x 60 tall inside a 28x64 canvas.
Canvas {
    width: 28
    height: 64

    Component.onCompleted: requestPaint()

    onPaint: {
        const ctx = getContext("2d");
        ctx.clearRect(0, 0, width, height);
        ctx.beginPath();
        ctx.moveTo(2, 63);
        ctx.lineTo(2, 27);
        ctx.arc(26, 27, 24, Math.PI, 1.5 * Math.PI);
        ctx.lineTo(26, 63);
        ctx.closePath();
        ctx.fillStyle = "#ddd3ba";
        ctx.fill();
        ctx.strokeStyle = "rgba(60,45,25,0.35)";
        ctx.lineWidth = 1;
        ctx.stroke();
        ctx.beginPath();
        ctx.moveTo(7, 63);
        ctx.lineTo(7, 34);
        ctx.strokeStyle = "rgba(255,255,255,0.35)";
        ctx.stroke();
        ctx.fillStyle = "rgba(60,45,25,0.18)";
        ctx.fillRect(2, 60, 24, 3);
    }
}
