import QtQuick
import Quickshell
import Quickshell.Io

Item {
    id: root

    required property string helper
    property string wallpaper: ""
    property string thumbnail: ""
    property bool stateReady: false
    property string error: ""
    property string gradedThumbnail: ""
    property var families: [
        {
            name: "Vanilla",
            variants: ["vanilla"]
        }
    ]
    property var saved: ({})
    property var drafts: ({})
    readonly property var selection: drafts[wallpaper] || saved[wallpaper] || ({
            palette: "vanilla",
            strength: 65
        })
    readonly property int familyIndex: Math.max(0, families.findIndex(family => family.variants.includes(selection.palette)))
    readonly property var variants: families[familyIndex].variants
    readonly property int variantIndex: Math.max(0, variants.indexOf(selection.palette))
    readonly property bool styled: selection.palette !== "vanilla"
    readonly property bool edited: Object.prototype.hasOwnProperty.call(drafts, wallpaper)
    readonly property string previewKey: JSON.stringify([thumbnail, selection.palette, selection.strength])

    function setSelection(palette, strength) {
        if (wallpaper === "" || !stateReady)
            return;
        drafts = Object.assign({}, drafts, {
            [wallpaper]: {
                palette: palette,
                strength: strength
            }
        });
    }

    function selectFamily(index) {
        const family = families[index];
        if (!family || index === familyIndex)
            return;
        const remembered = saved[wallpaper]?.palette;
        const variant = family.variants.includes(remembered) ? remembered : family.variants[0];
        setSelection(variant, selection.strength);
    }

    function selectVariant(index) {
        if (variants[index])
            setSelection(variants[index], selection.strength);
    }

    function stepFamily(direction) {
        const count = families.length;
        selectFamily((familyIndex + direction + count) % count);
    }

    function stepVariant(direction) {
        const count = variants.length;
        selectVariant((variantIndex + direction + count) % count);
    }

    function setStrength(value) {
        setSelection(selection.palette, Math.max(0, Math.min(100, Math.round(value))));
    }

    function styleArguments() {
        // Let the backend read its saved state when the selection has no edits.
        return edited ? ["--style", selection.palette, String(selection.strength)] : [];
    }

    onPreviewKeyChanged: {
        gradedThumbnail = "";
        previewDebounce.restart();
    }

    FileView {
        id: styleStore
        path: "file://" + (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/apos/wallpaper-styles.json"
        watchChanges: true
        printErrors: false
        onLoaded: {
            try {
                root.saved = JSON.parse(styleStore.text());
            } catch (error) {
                root.error = "Could not read saved wallpaper styles";
            }
            root.stateReady = true;
        }
        onFileChanged: reload()
        onLoadFailed: root.stateReady = true
    }

    Process {
        id: catalog
        command: [root.helper, "--styles"]
        running: true
        stdout: StdioCollector {
            id: catalogOutput
        }
        onExited: (code, status) => {
            if (code === 0 && status === 0) {
                try {
                    root.families = JSON.parse(catalogOutput.text);
                    return;
                } catch (error) {}
            }
            root.error = "Could not load Lutgen palettes";
        }
    }

    Timer {
        id: previewDebounce
        interval: 120
        onTriggered: {
            if (root.thumbnail !== "" && root.styled && root.selection.strength > 0 && !preview.running) {
                preview.requestKey = root.previewKey;
                preview.command = [root.helper, "--grade-preview", root.thumbnail, "--style", root.selection.palette, String(root.selection.strength)];
                preview.running = true;
            }
        }
    }

    Process {
        id: preview
        property string requestKey: ""
        stdout: StdioCollector {
            id: previewOutput
        }
        onExited: (code, status) => {
            if (requestKey !== root.previewKey) {
                previewDebounce.restart();
            } else if (code === 0 && status === 0) {
                root.gradedThumbnail = previewOutput.text.trim();
            }
        }
    }
}
