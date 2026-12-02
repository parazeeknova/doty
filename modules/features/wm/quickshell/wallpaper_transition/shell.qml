pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

ShellRoot {
    id: root

    readonly property string imagePath: Quickshell.env("DOTY_WALLPAPER_IMAGE")
    readonly property string fieldPath: Quickshell.env("DOTY_WALLPAPER_FIELD")
    readonly property bool outline: Quickshell.env("DOTY_WALLPAPER_MODE") === "outline"
    property real progress: 0
    property bool started: false

    function localUrl(path: string): url {
        return "file://" + path.split("/").map(part => encodeURIComponent(part)).join("/");
    }

    function maybeStart() {
        const windows = outputs.instances;
        if (!started && windows.length > 0 && windows.length === Quickshell.screens.length && windows.every(win => win.ready)) {
            started = true;
            reveal.start();
        }
    }

    // The new image stays above awww until the daemon has presented it.
    NumberAnimation {
        id: reveal

        target: root
        property: "progress"
        from: 0
        to: 1
        duration: 1100
        onFinished: handoff.running = true
    }

    Process {
        id: handoff

        command: ["awww", "img", root.imagePath, "--transition-type", "none"]
        onExited: (code, status) => {
            if (code === 0 && status === 0)
                settle.start();
            else
                Qt.exit(1);
        }
    }

    Timer {
        id: settle

        interval: 64
        onTriggered: Qt.quit()
    }

    Timer {
        interval: 3500
        running: true
        onTriggered: Qt.exit(1)
    }

    Variants {
        id: outputs

        model: Quickshell.screens
        onInstancesChanged: Qt.callLater(root.maybeStart)

        PanelWindow {
            id: window

            required property ShellScreen modelData
            readonly property bool ready: wallpaper.status === Image.Ready && field.status === Image.Ready

            screen: modelData
            color: "transparent"
            visible: root.started && ready
            exclusionMode: ExclusionMode.Ignore
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }
            mask: Region {}
            WlrLayershell.layer: WlrLayer.Bottom
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            WlrLayershell.namespace: "doty-wallpaper-transition"
            onReadyChanged: Qt.callLater(root.maybeStart)

            Image {
                id: field

                visible: false
                asynchronous: true
                source: root.localUrl(root.fieldPath)
                onStatusChanged: {
                    if (status === Image.Error)
                        Qt.exit(1);
                }
            }

            Image {
                id: wallpaper

                visible: false
                asynchronous: true
                source: field.status === Image.Ready ? root.localUrl(root.imagePath) : ""
                // Ask the decoder for a display-sized image with its aspect ratio intact.
                sourceSize.width: {
                    const scaledWidth = Math.max(window.modelData.width, window.modelData.height * 16 / 9);
                    return Math.min(4096, Math.ceil(scaledWidth * window.modelData.devicePixelRatio));
                }
                onStatusChanged: {
                    if (status === Image.Error)
                        Qt.exit(1);
                }
            }

            ShaderEffect {
                anchors.fill: parent
                property var wallpaperTexture: wallpaper
                property var fieldTexture: field
                property real progress: root.progress
                property real outlineMode: root.outline ? 1 : 0
                property vector2d grid: Qt.vector2d(field.sourceSize.width, field.sourceSize.height)
                property vector2d crop: {
                    const imageAspect = wallpaper.sourceSize.width / Math.max(1, wallpaper.sourceSize.height);
                    const screenAspect = width / Math.max(1, height);
                    return Qt.vector2d(Math.min(1, screenAspect / imageAspect), Math.min(1, imageAspect / screenAspect));
                }

                fragmentShader: Qt.resolvedUrl("outline.frag.qsb")
                onStatusChanged: {
                    if (status === ShaderEffect.Error)
                        Qt.exit(1);
                }
            }
        }
    }
}
