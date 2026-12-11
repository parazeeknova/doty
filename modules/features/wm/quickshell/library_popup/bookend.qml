import QtQuick

// Shelf bookend (gloss): a cream arch block that sits on the plank at
// the end of a run of books.
Canvas {
    width: 30
    height: 64

    Component.onCompleted: requestPaint()

    onPaint: {
        const ctx = getContext("2d");
        ctx.clearRect(0, 0, width, height);
        ctx.beginPath();
        ctx.moveTo(3, 63);
        ctx.lineTo(3, 30);
        ctx.arc(15, 30, 12, Math.PI, 0);
        ctx.lineTo(27, 63);
        ctx.closePath();
        ctx.fillStyle = "#ddd3ba";
        ctx.fill();
        ctx.strokeStyle = "rgba(60,45,25,0.35)";
        ctx.lineWidth = 1;
        ctx.stroke();
        ctx.beginPath();
        ctx.moveTo(7, 63);
        ctx.lineTo(7, 36);
        ctx.strokeStyle = "rgba(255,255,255,0.35)";
        ctx.stroke();
    }
}
