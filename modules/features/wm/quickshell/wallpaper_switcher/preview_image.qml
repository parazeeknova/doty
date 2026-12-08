pragma ComponentBehavior: Bound

import QtQuick

Item {
    id: preview

    property url source
    property int front: 0
    readonly property var layers: [first, second]

    function load() {
        if (source.toString() === "" || !layers[front] || !layers[1 - front] || layers[front].source === source)
            return;
        const next = layers[1 - front];
        next.source = source;
        if (next.status === Image.Ready)
            front = next.slot;
    }

    onSourceChanged: load()
    Component.onCompleted: load()

    component Layer: Image {
        id: layer
        required property int slot
        anchors.fill: parent
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        retainWhileLoading: true
        z: preview.front === slot ? 1 : 0
        opacity: preview.front === slot || preview.layers[preview.front].opacity < 1 ? 1 : 0

        Behavior on opacity {
            NumberAnimation {
                duration: 180
                easing.type: Easing.OutCubic
            }
        }

        onStatusChanged: {
            if (status === Image.Ready && source === preview.source)
                preview.front = slot;
        }
    }

    Layer {
        id: first
        slot: 0
    }

    Layer {
        id: second
        slot: 1
    }
}
