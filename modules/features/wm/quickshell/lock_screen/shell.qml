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
    property bool rejected: false
    property bool authenticated: false
    property date currentTime: new Date()
    property real entrance: 0
    property real exitProgress: 0
    signal focusRequested
    readonly property string captureDirectory: Quickshell.env("DOTY_LOCK_CAPTURE_DIR")
    readonly property list<string> capturedOutputs: Quickshell.env("DOTY_LOCK_CAPTURE_OUTPUTS").split("\n")

    function snapshotFor(output: string, level: string): url {
        const fileName = output + ".jpg";
        if (!captureDirectory || !capturedOutputs.includes(fileName))
            return "";
        return "file://" + (captureDirectory + "/" + level + fileName).split("/").map(encodeURIComponent).join("/");
    }

    function playCue(fileName: string): void {
        Quickshell.execDetached(["pw-play", "--media-role", "Event", Quickshell.shellPath(fileName)]);
    }

    function submit(password: string): void {
        if (!sessionLock.secure || pam.active || authenticated || password.length === 0)
            return;

        clearFeedback();
        response = password;
        if (!pam.start()) {
            response = "";
            feedback = "Authentication unavailable. Try again.";
        }
    }

    function clearFeedback(): void {
        feedback = "";
        rejected = false;
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: root.currentTime = new Date()
    }

    IpcHandler {
        target: "lockscreen"

        function refocus(): void {
            root.currentTime = new Date();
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
            } else if (result === PamResult.Failed) {
                root.rejected = true;
            } else {
                root.feedback = "Authentication unavailable. Try again.";
            }
        }
    }

    NumberAnimation {
        id: lockAnimation
        target: root
        property: "entrance"
        to: 1
        duration: 470
        easing.type: Easing.OutQuad
    }

    SequentialAnimation {
        id: unlockAnimation

        NumberAnimation {
            target: root
            property: "exitProgress"
            to: 1
            duration: 390
            easing.type: Easing.InOutSine
        }

        // Give the compositor time to present the last snapshot frame before revealing the session.
        PauseAnimation {
            duration: 32
        }

        onFinished: {
            sessionLock.locked = false;
            root.playCue("unlock.mp3");
            Qt.callLater(Qt.quit);
        }
    }

    WlSessionLock {
        id: sessionLock
        locked: true

        onSecureStateChanged: {
            if (secure && root.entrance === 0 && !lockAnimation.running) {
                lockAnimation.start();
                root.playCue("lock.mp3");
            }
        }

        surface: WlSessionLockSurface {
            id: surface
            color: "#15130c"

            LockView {
                id: view
                anchors.fill: parent
                backgroundImage: root.snapshotFor(surface.screen?.name ?? "", "")
                softBackgroundImage: root.snapshotFor(surface.screen?.name ?? "", "soft/")
                blurredBackgroundImage: root.snapshotFor(surface.screen?.name ?? "", "blur/")
                time: root.currentTime
                entrance: root.entrance
                exitProgress: root.exitProgress
                busy: pam.active
                authenticated: root.authenticated
                rejected: root.rejected
                feedback: root.feedback
                onSubmitted: value => root.submit(value)
                onClearFeedback: root.clearFeedback()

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
