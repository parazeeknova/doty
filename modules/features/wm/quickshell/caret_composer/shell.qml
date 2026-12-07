import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

ShellRoot {
    id: root

    property var palette: ({})
    property bool glassEnabled: false
    readonly property color background: palette.bg_dark || "#191b23"
    readonly property color surface: palette.bg || "#242633"
    readonly property color foreground: palette.fg || "#e8e9f2"
    readonly property color accent: palette.accent || "#aabaff"
    readonly property bool singleLine: Quickshell.env("APOS_COMPOSE_SINGLE_LINE") === "1"
    property bool saving: false
    property string errorMessage: ""

    function save() {
        if (!input.loaded || saving)
            return;
        if (singleLine && /[\u0000-\u001f\u007f-\u009f]/.test(editor.text)) {
            errorMessage = "Use the CLI’s external editor for multiline prompts.";
            return;
        }
        saving = true;
        errorMessage = "";
        output.setText(editor.text);
    }

    FileView {
        path: Quickshell.env("HOME") + "/.cache/quickshell/glass_state"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.glassEnabled = text().trim() === "true"
    }

    FileView {
        path: (Quickshell.env("XDG_CACHE_HOME") || Quickshell.env("HOME") + "/.cache") + "/quickshell/colors.json"
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                root.palette = JSON.parse(text());
            } catch (error) {
                root.palette = ({});
            }
        }
    }

    FileView {
        id: input

        path: Quickshell.env("APOS_COMPOSE_INPUT")
        onLoaded: {
            editor.text = text();
            editor.cursorPosition = editor.length;
            editor.forceActiveFocus();
        }
    }

    FileView {
        id: output

        path: Quickshell.env("APOS_COMPOSE_OUTPUT")
        preload: false
        printErrors: false
        onSaved: Qt.quit()
        onSaveFailed: {
            root.saving = false;
            root.errorMessage = "Could not save the draft.";
        }
    }

    FloatingWindow {
        implicitWidth: 610
        implicitHeight: 244
        minimumSize: Qt.size(340, 180)
        title: "Apostrophe Prompt Composer"
        color: root.glassEnabled ? Qt.alpha(root.background, 0.85) : root.background
        onVisibleChanged: if (!visible)
            Qt.quit()

        Shortcut {
            sequence: "Ctrl+Return"
            onActivated: root.save()
        }

        Shortcut {
            sequence: "Escape"
            onActivated: Qt.quit()
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 12
            spacing: 10

            ScrollView {
                Layout.fillWidth: true
                Layout.fillHeight: true

                TextArea {
                    id: editor

                    focus: true
                    readOnly: !input.loaded || root.saving
                    selectByMouse: true
                    wrapMode: TextEdit.Wrap
                    textFormat: TextEdit.PlainText
                    placeholderText: "Write a prompt"
                    color: root.foreground
                    selectionColor: root.accent
                    selectedTextColor: root.background
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 14
                    background: Rectangle {
                        color: root.glassEnabled ? Qt.alpha(root.surface, 0.70) : root.surface
                        border.width: 1
                        border.color: root.accent
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true

                Text {
                    Layout.fillWidth: true
                    text: root.errorMessage
                    color: root.accent
                    elide: Text.ElideRight
                }

                Button {
                    text: "Cancel"
                    onClicked: Qt.quit()
                }

                Button {
                    text: "Use draft · Ctrl+Enter"
                    enabled: input.loaded && !root.saving
                    onClicked: root.save()
                }
            }
        }
    }
}
