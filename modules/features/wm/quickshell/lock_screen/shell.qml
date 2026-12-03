pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam
import Quickshell.Wayland

ShellRoot {
    id: root

    property string response: ""
    property string feedback: ""
    property bool authenticated: false
    property real entrance: 0
    property real exitProgress: 0
    signal focusRequested
    readonly property string home: Quickshell.env("HOME")
    readonly property string wallpaperPath: wallpaperState.text().trim()
    readonly property url wallpaper: /\.(avif|bmp|gif|jpe?g|jxl|png|webp)$/i.test(wallpaperPath) && wallpaperPath.startsWith("/") ? "file://" + wallpaperPath.split("/").map(encodeURIComponent).join("/") : ""

    function submit(password: string): void {
        if (!sessionLock.secure || pam.active || authenticated || password.length === 0)
            return;

        feedback = "";
        response = password;
        if (!pam.start()) {
            response = "";
            feedback = "Authentication unavailable. Try again.";
        }
    }

    FileView {
        id: wallpaperState
        path: root.home + "/.cache/last_wallpaper"
        printErrors: false
    }

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
    }

    IpcHandler {
        target: "lockscreen"

        function refocus(): void {
            if (sessionLock.secure)
                root.focusRequested();
        }
    }

    PamContext {
        id: pam
        config: "doty-lock"

        onPamMessage: {
            if (!responseRequired)
                return;
            if (root.response.length === 0) {
                abort();
                return;
            }
            const password = root.response;
            root.response = "";
            respond(password);
        }

        onCompleted: result => {
            root.response = "";
            if (result === PamResult.Success && sessionLock.secure) {
                root.authenticated = true;
                unlockAnimation.start();
            } else {
                root.feedback = result === PamResult.Failed ? "Incorrect password. Try again." : "Authentication unavailable. Try again.";
            }
        }
    }

    NumberAnimation {
        id: lockAnimation
        target: root
        property: "entrance"
        to: 1
        duration: 360
        easing.type: Easing.OutCubic
    }

    NumberAnimation {
        id: unlockAnimation
        target: root
        property: "exitProgress"
        to: 1
        duration: 240
        easing.type: Easing.InOutQuad
        onFinished: {
            sessionLock.locked = false;
            Qt.callLater(Qt.quit);
        }
    }

    WlSessionLock {
        id: sessionLock
        locked: true

        onSecureStateChanged: if (secure)
            lockAnimation.start()

        surface: WlSessionLockSurface {
            color: "#15130c"

            LockView {
                id: view
                anchors.fill: parent
                wallpaper: root.wallpaper
                time: clock.date
                entrance: root.entrance
                exitProgress: root.exitProgress
                busy: pam.active || root.authenticated
                feedback: root.feedback
                onSubmitted: value => root.submit(value)
                onClearFeedback: root.feedback = ""

                Connections {
                    target: root
                    function onFocusRequested(): void {
                        view.refocus();
                    }
                }
            }
        }
    }
}
