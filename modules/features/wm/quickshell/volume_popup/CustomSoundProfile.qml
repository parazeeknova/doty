import QtQuick
import QtQuick.Controls.Basic

FocusScope {
    id: editor

    required property var profileTheme
    required property var frequencies
    required property bool customized
    property var gains: []
    property bool surround: false
    property bool leveler: false
    property bool dirty: false
    property int selectedControl: 0
    property bool keyboardActive: false
    readonly property var actions: [
        {
            label: "Surround " + (surround ? "on" : "off"),
            action: "surround",
            enabled: true
        },
        {
            label: "Leveler " + (leveler ? "on" : "off"),
            action: "leveler",
            enabled: true
        },
        {
            label: "Cancel",
            action: "cancel",
            enabled: true
        },
        {
            label: "Reset",
            action: "reset",
            enabled: customized
        },
        {
            label: "Apply",
            action: "apply",
            enabled: dirty
        }
    ]

    implicitHeight: controls.implicitHeight
    signal applyRequested(var settings)
    signal resetRequested
    signal canceled

    function begin(settings, keyboard) {
        gains = settings.gains.slice();
        surround = settings.surround;
        leveler = settings.leveler;
        dirty = false;
        selectedControl = 0;
        keyboardActive = keyboard;
        Qt.callLater(() => {
            if (editor.visible)
                editor.forceActiveFocus();
        });
    }

    function setGain(index, decibels) {
        if (gains[index] === decibels)
            return;
        const next = gains.slice();
        next[index] = decibels;
        gains = next;
        dirty = true;
    }

    function activate(action) {
        switch (action) {
        case "surround":
            surround = !surround;
            dirty = true;
            break;
        case "leveler":
            leveler = !leveler;
            dirty = true;
            break;
        case "cancel":
            canceled();
            break;
        case "reset":
            if (customized)
                resetRequested();
            break;
        case "apply":
            if (dirty)
                applyRequested({
                    gains: gains,
                    surround: surround,
                    leveler: leveler
                });
            break;
        }
    }

    Keys.priority: Keys.BeforeItem
    Keys.onPressed: event => {
        const count = frequencies.length + actions.length;
        if (event.key === Qt.Key_Escape) {
            canceled();
        } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab || event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
            const backwards = event.key === Qt.Key_Backtab || event.key === Qt.Key_Left || (event.modifiers & Qt.ShiftModifier);
            selectedControl = (selectedControl + (backwards ? -1 : 1) + count) % count;
        } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
            const offset = event.key === Qt.Key_Up ? 1 : -1;
            if (selectedControl < frequencies.length)
                setGain(selectedControl, Math.max(-12, Math.min(12, gains[selectedControl] + offset)));
            else
                selectedControl = (selectedControl + offset + count) % count;
        } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Space) && selectedControl >= frequencies.length) {
            if (!event.isAutoRepeat)
                activate(actions[selectedControl - frequencies.length].action);
        } else {
            return;
        }
        keyboardActive = true;
        event.accepted = true;
    }

    Column {
        id: controls
        width: parent.width
        spacing: 5

        Row {
            id: bands
            width: parent.width
            spacing: 2

            Repeater {
                model: editor.frequencies
                delegate: Rectangle {
                    id: band
                    required property int index
                    required property int modelData
                    readonly property int gain: editor.gains[index] ?? 0
                    width: (bands.width - bands.spacing * (editor.frequencies.length - 1)) / editor.frequencies.length
                    height: bandControls.implicitHeight
                    color: editor.keyboardActive && editor.selectedControl === index ? "#30d5c4a1" : "transparent"

                    Column {
                        id: bandControls
                        width: parent.width
                        spacing: 2

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: band.gain > 0 ? "+" + band.gain : String(band.gain)
                            font.pixelSize: 9
                            color: editor.profileTheme.accent
                        }
                        Slider {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: parent.width
                            height: 64
                            orientation: Qt.Vertical
                            from: -12
                            to: 12
                            stepSize: 1
                            snapMode: Slider.SnapAlways
                            value: band.gain
                            focusPolicy: Qt.NoFocus
                            palette.highlight: editor.profileTheme.accent
                            palette.mid: editor.profileTheme.bg_light
                            Accessible.name: band.modelData + " Hz gain in decibels"
                            onMoved: {
                                editor.selectedControl = band.index;
                                editor.setGain(band.index, Math.round(value));
                            }
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: band.modelData < 1000 ? String(band.modelData) : (band.modelData / 1000) + "k"
                            font.pixelSize: 9
                            color: editor.profileTheme.accent
                        }
                    }
                }
            }
        }

        Flow {
            width: parent.width
            spacing: 4

            Repeater {
                model: editor.actions
                delegate: Button {
                    required property int index
                    required property var modelData
                    height: 18
                    leftPadding: 5
                    rightPadding: 5
                    topPadding: 0
                    bottomPadding: 0
                    text: modelData.label
                    enabled: modelData.enabled
                    focusPolicy: Qt.NoFocus
                    font.pixelSize: 9
                    palette.button: editor.profileTheme.bg_light
                    palette.buttonText: editor.profileTheme.accent
                    highlighted: editor.keyboardActive && editor.selectedControl === editor.frequencies.length + index
                    onClicked: editor.activate(modelData.action)
                }
            }
        }
    }
}
