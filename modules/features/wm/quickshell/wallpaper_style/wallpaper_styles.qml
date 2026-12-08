import QtQuick
import Quickshell
import Quickshell.Io

Item {
    id: root

    required property string helper
    property string wallpaper: ""
    property bool stateReady: false
    property string error: ""
    property var families: [
        {
            name: "Vanilla",
            variants: ["vanilla"]
        }
    ]
    property var saved: ({})
    property var drafts: ({})
    signal draftChanged(string path, string palette, int strength)
    readonly property var selection: drafts[wallpaper] || saved[wallpaper] || ({
            palette: "vanilla",
            strength: 65
        })
    readonly property int familyIndex: Math.max(0, families.findIndex(family => family.variants.includes(selection.palette)))
    readonly property var variants: families[familyIndex].variants
    readonly property int variantIndex: Math.max(0, variants.indexOf(selection.palette))
    readonly property bool styled: selection.palette !== "vanilla"
    readonly property bool edited: Object.prototype.hasOwnProperty.call(drafts, wallpaper)

    function setSelection(palette, strength) {
        if (wallpaper === "" || !stateReady)
            return;
        if (selection.palette === palette && selection.strength === strength)
            return;
        drafts = Object.assign({}, drafts, {
            [wallpaper]: {
                palette: palette,
                strength: strength
            }
        });
        draftChanged(wallpaper, palette, strength);
    }

    function variantLabel(palette) {
        const family = families.find(entry => entry.variants.includes(palette));
        return family?.labels?.[palette] ?? palette;
    }

    function paletteForFamily(family) {
        if (family.variants.includes(selection.palette))
            return selection.palette;
        const remembered = saved[wallpaper]?.palette;
        return family.variants.includes(remembered) ? remembered : family.variants[0];
    }

    function selectFamily(index) {
        const family = families[index];
        if (family)
            setSelection(paletteForFamily(family), selection.strength);
    }

    function selectVariant(index) {
        if (variants[index])
            setSelection(variants[index], selection.strength);
    }

    function stepFamily(direction) {
        selectFamily(Math.max(0, Math.min(families.length - 1, familyIndex + direction)));
    }

    function stepVariant(direction) {
        selectVariant(Math.max(0, Math.min(variants.length - 1, variantIndex + direction)));
    }

    function setStrength(value) {
        setSelection(selection.palette, Math.max(0, Math.min(100, Math.round(value))));
    }

    function styleArguments() {
        // Let the backend read its saved state when the selection has no edits.
        return edited ? ["--style", selection.palette, String(selection.strength)] : [];
    }

    function clearDraft(path = wallpaper) {
        if (!Object.prototype.hasOwnProperty.call(drafts, path))
            return;
        const next = Object.assign({}, drafts);
        delete next[path];
        drafts = next;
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
}
