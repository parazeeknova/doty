import QtQuick

Canvas {
    id: arrow

    required property bool expanded
    required property bool vertical
    required property bool animEnabled
    required property color ink

    implicitWidth: 12
    implicitHeight: 12
    antialiasing: true
    // Point toward the drawer direction when closed (up for left bar, left for top bar)
    // and flip 180 deg when opened.
    rotation: vertical ? (expanded ? 180 : 0) : (expanded ? 90 : -90)

    Behavior on rotation {
        enabled: arrow.animEnabled
        NumberAnimation {
            duration: 200
            easing.type: Easing.InOutCubic
        }
    }

    Behavior on ink {
        ColorAnimation {
            duration: 110
        }
    }

    onInkChanged: requestPaint()
    onAvailableChanged: if (available)
        requestPaint()

    onPaint: {
        const ctx = getContext("2d");
        ctx.clearRect(0, 0, width, height);
        ctx.strokeStyle = ink;
        ctx.lineWidth = 1.5;
        ctx.lineCap = "round";
        ctx.lineJoin = "round";
        ctx.beginPath();
        ctx.moveTo(2.75, 7.625);
        ctx.lineTo(6, 4.375);
        ctx.lineTo(9.25, 7.625);
        ctx.stroke();
    }
}
