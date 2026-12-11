import QtQuick

// Shelf bookend (gloss): a cream arch block that sits on the plank at
// the end of a run of books.
Canvas {
    width: 36
    height: 76

    Component.onCompleted: requestPaint()

    onPaint: {
        const ctx = getContext("2d");
        ctx.clearRect(0, 0, width, height);
        ctx.beginPath();
        ctx.moveTo(3, 75);
        ctx.lineTo(3, 34);
        ctx.arc(18, 34, 15, Math.PI, 0);
        ctx.lineTo(33, 75);
        ctx.closePath();
        ctx.fillStyle = "#ddd3ba";
        ctx.fill();
        ctx.strokeStyle = "rgba(60,45,25,0.35)";
        ctx.lineWidth = 1;
        ctx.stroke();
        ctx.beginPath();
        ctx.moveTo(8, 75);
        ctx.lineTo(8, 40);
        ctx.strokeStyle = "rgba(255,255,255,0.35)";
        ctx.stroke();
        ctx.fillStyle = "rgba(60,45,25,0.18)";
        ctx.fillRect(3, 72, 30, 3);
    }
}
