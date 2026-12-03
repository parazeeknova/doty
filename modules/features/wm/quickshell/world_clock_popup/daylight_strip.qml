pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: strip

    required property var daylight
    required property color foreground
    required property color background
    required property color sunColor
    required property bool scrubbing
    signal scrubStarted(real fraction)
    signal scrubMoved(real fraction)
    signal scrubFinished

    implicitHeight: 9

    Rectangle {
        id: track
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        height: 3
        radius: height / 2
        color: Qt.alpha(strip.foreground, 0.10)

        Repeater {
            model: strip.daylight?.spans ?? []

            Rectangle {
                required property var modelData
                x: track.width * modelData[0]
                width: Math.max(1, track.width * (modelData[1] - modelData[0]))
                height: track.height
                radius: height / 2
                color: Qt.alpha(strip.foreground, 0.28)
            }
        }
    }

    Rectangle {
        id: marker
        visible: Boolean(strip.daylight)
        width: 9
        height: width
        x: Math.round(strip.width * (strip.daylight?.progress ?? 0) - width / 2)
        anchors.verticalCenter: parent.verticalCenter
        radius: width / 2
        color: strip.daylight?.lit ? strip.sunColor : strip.background

        Behavior on x {
            enabled: !strip.scrubbing
            NumberAnimation {
                duration: 340
                easing.type: Easing.OutCubic
            }
        }

        Canvas {
            anchors.fill: parent
            visible: !strip.daylight?.lit
            readonly property real phase: strip.daylight?.phase ?? 0
            readonly property color ink: strip.foreground
            onPhaseChanged: requestPaint()
            onInkChanged: requestPaint()
            onAvailableChanged: if (available)
                requestPaint()

            onPaint: {
                const ctx = getContext("2d");
                const radius = width / 2;
                const waxing = phase <= 0.5 ? 1 : -1;
                const terminator = Math.cos(2 * Math.PI * phase);
                ctx.clearRect(0, 0, width, height);
                ctx.beginPath();
                ctx.arc(radius, radius, radius, 0, 2 * Math.PI);
                ctx.fillStyle = Qt.alpha(ink, 0.20);
                ctx.fill();
                ctx.beginPath();
                ctx.moveTo(radius, 0);
                for (let i = 1; i <= 12; i++) {
                    const angle = Math.PI * i / 12;
                    ctx.lineTo(radius + waxing * radius * Math.sin(angle), radius - radius * Math.cos(angle));
                }
                for (let i = 11; i >= 0; i--) {
                    const angle = Math.PI * i / 12;
                    ctx.lineTo(radius + waxing * radius * terminator * Math.sin(angle), radius - radius * Math.cos(angle));
                }
                ctx.closePath();
                ctx.fillStyle = ink;
                ctx.fill();
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        anchors.topMargin: -4
        anchors.bottomMargin: -4
        enabled: Boolean(strip.daylight)
        cursorShape: Qt.SizeHorCursor
        preventStealing: true

        function position(x) {
            return Math.max(0, Math.min(1, x / width));
        }

        onPressed: mouse => strip.scrubStarted(position(mouse.x))
        onPositionChanged: mouse => {
            if (pressed)
                strip.scrubMoved(position(mouse.x));
        }
        onReleased: strip.scrubFinished()
        onCanceled: strip.scrubFinished()
    }
}
