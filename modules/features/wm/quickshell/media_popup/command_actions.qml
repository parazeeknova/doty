pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell.Io

ColumnLayout {
    id: root

    required property var theme
    property string initialGroup: ""
    property bool expanded: false
    property bool requested: false
    property var sections: []
    property var selectedGroup: null
    readonly property var results: {
        const words = query.text.toLowerCase().trim().split(/\s+/).filter(word => word.length);
        if (words.length) {
            return leaves(sections, []).filter(item => {
                const text = [item.label, item.category, item.summary, item.keys].join(" ").toLowerCase();
                return words.every(word => text.includes(word));
            });
        }
        return selectedGroup ? selectedGroup.children : leaves(sections, []).sort((a, b) => Number(b.quick) - Number(a.quick));
    }
    property int selected: 0
    property bool failed: false
    signal opened
    signal chosen(string command)
    signal dismissed

    function focusSearch() {
        query.forceActiveFocus();
    }

    function leaves(items, result) {
        for (const item of items) {
            if (item.children.length)
                leaves(item.children, result);
            else
                result.push(item);
        }
        return result;
    }

    function findGroup(items, group) {
        for (const item of items) {
            if (!item.children.length)
                continue;
            if (item.group === group)
                return item;
            const descendant = findGroup(item.children, group);
            if (descendant)
                return descendant;
        }
        return null;
    }

    function browse(group) {
        selectedGroup = group;
        query.clear();
        focusSearch();
    }

    function iconFor(item) {
        const category = sections.find(section => section.label === item.category);
        return item.icon || category?.icon || "›";
    }

    function activate(item) {
        if (!item)
            return;
        if (item.children.length)
            browse(item);
        else
            chosen(item.choice);
    }

    function syncSearch() {
        if (expanded && !requested) {
            requested = true;
            entries.running = true;
        } else if (!expanded) {
            query.clear();
            selectedGroup = null;
        }
    }

    Component.onCompleted: syncSearch()
    onExpandedChanged: syncSearch()

    onResultsChanged: {
        selected = results.length ? 0 : -1;
        actions.positionViewAtBeginning();
    }
    spacing: 3

    Process {
        id: entries
        command: ["wabi-desktop", "menu", "entries"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.sections = JSON.parse(text);
                    if (root.expanded)
                        root.selectedGroup = root.findGroup(root.sections, root.initialGroup);
                } catch (_) {
                    root.failed = true;
                }
            }
        }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 21
        color: root.theme.bg_dark
        border.color: root.expanded || searchArea.containsMouse ? root.theme.accent : root.theme.bg_light

        Text {
            id: searchIcon
            anchors.left: parent.left
            anchors.leftMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            text: ""
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 10
            color: root.theme.accent
        }

        MouseArea {
            id: searchArea
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.IBeamCursor
            onClicked: root.opened()
        }

        TextInput {
            id: query
            anchors.fill: parent
            anchors.leftMargin: searchIcon.width + 16
            anchors.rightMargin: 7
            verticalAlignment: TextInput.AlignVCenter
            clip: true
            color: root.theme.fg
            selectionColor: root.theme.bg_light
            selectedTextColor: root.theme.fg
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 10
            activeFocusOnTab: false
            onActiveFocusChanged: {
                if (activeFocus && !root.expanded)
                    root.opened();
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: !query.text.length
                text: "Search media actions"
                font: query.font
                color: root.theme.fg_light
            }
            Keys.onPressed: function (event) {
                if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_K) {
                    root.dismissed();
                } else if (event.key === Qt.Key_Escape) {
                    if (query.text.length)
                        query.clear();
                    else if (root.selectedGroup)
                        root.browse(null);
                    else
                        root.dismissed();
                } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
                    if (root.results.length) {
                        root.selected = Math.max(0, Math.min(root.results.length - 1, root.selected + (event.key === Qt.Key_Up ? -1 : 1)));
                        actions.positionViewAtIndex(root.selected, ListView.Contain);
                    }
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    root.activate(root.results[root.selected]);
                } else {
                    return;
                }
                event.accepted = true;
            }
        }
    }

    ListView {
        id: groups
        visible: root.expanded
        Layout.fillWidth: true
        Layout.preferredHeight: 16
        orientation: ListView.Horizontal
        clip: true
        spacing: 3
        model: [
            {
                label: "All",
                children: []
            }
        ].concat(root.sections.filter(item => item.children.length))

        delegate: Item {
            id: chip
            required property int index
            required property var modelData
            readonly property bool active: index === 0 ? !root.selectedGroup : modelData === root.selectedGroup
            width: chipText.implicitWidth + 6
            height: groups.height
            Text {
                id: chipText
                anchors.centerIn: parent
                text: (chip.modelData.icon ? chip.modelData.icon + " " : "") + chip.modelData.label
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 10
                color: chip.active || chipMouse.containsMouse ? root.theme.accent : root.theme.fg_light
            }
            MouseArea {
                id: chipMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.browse(chip.index ? chip.modelData : null)
            }
        }
    }

    ListView {
        id: actions
        visible: root.expanded
        Layout.fillWidth: true
        Layout.preferredHeight: Math.min(Math.max(1, root.results.length), 5) * 20
        clip: true
        model: root.results
        currentIndex: root.selected

        delegate: Item {
            id: row
            required property int index
            required property var modelData
            readonly property bool active: root.selected === index
            width: actions.width
            height: 20

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 7
                anchors.rightMargin: 7
                spacing: 7

                Text {
                    Layout.preferredWidth: 14
                    text: root.iconFor(row.modelData)
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 10
                    color: row.active ? root.theme.accent : root.theme.fg_light
                }
                Text {
                    Layout.fillWidth: true
                    text: row.modelData.label + (row.modelData.children.length ? " ›" : "")
                    elide: Text.ElideRight
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 10
                    color: row.active ? root.theme.accent : root.theme.fg
                }
            }
            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: root.selected = row.index
                onClicked: root.activate(row.modelData)
            }
        }

        Text {
            anchors.centerIn: parent
            visible: !root.results.length
            text: root.failed ? "Could not load commands" : (root.sections.length ? "No matching commands" : "Loading commands…")
            color: root.theme.fg_light
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 10
        }
    }
}
