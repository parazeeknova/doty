pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as Controls
import QtQuick3D
import "look.js" as Look

Rectangle {
    id: shelf

    required property var books
    required property var libraryAppearance
    required property var themeObj
    required property string libraryDir
    property int currentBook: 0
    property int recentBook: 0
    property bool canSelect: true
    property int hoveredBook: 0
    readonly property bool searchFocused: searchField.activeFocus
    signal bookSelected(int bookId)
    signal searchDismissed

    readonly property var catalog: shelfBooks()
    readonly property var fullLayout: Look.layoutBooks(catalog)
    readonly property var matches: {
        var query = searchField.text.trim().toLowerCase();
        return query ? catalog.filter(book => [book.title, book.author, book.category].join(" ").toLowerCase().includes(query)) : catalog;
    }
    readonly property var layout: matches === catalog ? fullLayout : Look.layoutBooks(matches)
    readonly property int topInset: 16
    readonly property real plankY: fullLayout.area + topInset
    readonly property real bookOffset: plankY - layout.area
    readonly property real shelfHeight: plankY + Look.PLANK_H + 3

    implicitHeight: searchField.y + searchField.height + 6
    color: "transparent"
    clip: true

    function shelfBooks() {
        var byPath = new Map(books.map(book => [String(book.source_path || ""), book]));
        var matched = new Set();
        var result = [];
        for (var appearance of libraryAppearance) {
            var book = byPath.get(appearance.path);
            if (book) {
                result.push(Object.assign({}, appearance, {
                    "bookId": book.id
                }));
                matched.add(book.id);
            }
        }
        for (var book of books) {
            if (matched.has(book.id))
                continue;
            var path = String(book.source_path || "");
            var relative = path.startsWith(libraryDir + "/") ? path.slice(libraryDir.length + 1) : "";
            result.push({
                "id": relative || path || String(book.id),
                "bookId": book.id,
                "title": book.title,
                "author": book.author,
                "category": relative.includes("/") ? relative.split("/")[0] : "Unsorted",
                "pages": book.anchors
            });
        }
        // Stable sorting keeps the Library helper's order within a category.
        result.sort((a, b) => a.category.toLowerCase().localeCompare(b.category.toLowerCase()));
        var recent = result.findIndex(book => book.bookId === recentBook);
        if (recent > 0)
            result.unshift(result.splice(recent, 1)[0]);
        return result;
    }

    function scrollToBook() {
        var item = layout.items.find(item => item.book.bookId === currentBook);
        if (item)
            shelfScroll.contentX = Math.max(0, Math.min(shelfScroll.contentWidth - shelfScroll.width, item.x + item.look.w / 2 - shelfScroll.width / 2));
    }

    Component.onCompleted: Qt.callLater(shelf.scrollToBook)
    onLibraryAppearanceChanged: Qt.callLater(shelf.scrollToBook)

    Rectangle {
        x: Look.PAD - shelfScroll.contentX
        y: shelf.plankY
        width: Math.max(shelf.width, shelf.layout.contentWidth - Look.PAD) - Look.PAD
        height: Look.PLANK_H
        gradient: Gradient {
            GradientStop {
                position: 0
                color: "#a3805a"
            }
            GradientStop {
                position: 0.35
                color: "#8a6844"
            }
            GradientStop {
                position: 1
                color: "#5d4630"
            }
        }

        Rectangle {
            y: parent.height
            width: parent.width
            height: 3
            color: Qt.rgba(0, 0, 0, 0.3)
        }
    }

    View3D {
        width: parent.width
        height: shelf.shelfHeight
        camera: shelfCamera
        environment: SceneEnvironment {
            backgroundMode: SceneEnvironment.Transparent
            antialiasingMode: SceneEnvironment.MSAA
            antialiasingQuality: SceneEnvironment.Medium
        }

        OrthographicCamera {
            id: shelfCamera
            position: Qt.vector3d(shelfScroll.contentX + shelf.width / 2, shelf.shelfHeight / 2, 500)
        }

        DirectionalLight {
            eulerRotation: Qt.vector3d(-30, -35, 0)
            ambientColor: "#555555"
        }

        Repeater3D {
            model: shelf.layout.items

            delegate: Loader3D {
                id: volumeLoader

                required property var modelData
                readonly property var itemLook: modelData.look
                readonly property var itemBook: modelData.book
                readonly property bool lifted: shelf.hoveredBook === itemBook.bookId
                active: modelData.x + itemLook.w + 100 > shelfScroll.contentX && modelData.x - 100 < shelfScroll.contentX + shelf.width
                x: modelData.x + itemLook.w / 2
                y: shelf.shelfHeight - shelf.bookOffset - modelData.y - itemLook.h / 2 + (lifted ? 12 : 0)

                Behavior on y {
                    NumberAnimation {
                        duration: 220
                        easing.type: Easing.OutCubic
                    }
                }

                sourceComponent: Component {
                    Node {
                        eulerRotation.y: -9

                        Model {
                            source: "#Cube"
                            z: -11
                            scale: Qt.vector3d((volumeLoader.itemLook.w - 2) / 100, (volumeLoader.itemLook.h - 4) / 100, 0.22)
                            materials: PrincipledMaterial {
                                baseColor: "#d7c9a8"
                                roughness: 1
                            }
                        }

                        Repeater3D {
                            model: 2
                            delegate: Model {
                                required property int index
                                source: "#Cube"
                                x: (index === 0 ? -1 : 1) * (volumeLoader.itemLook.w / 2 - 0.5)
                                z: -11
                                scale: Qt.vector3d(0.012, volumeLoader.itemLook.h / 100, 0.24)
                                materials: PrincipledMaterial {
                                    baseColor: volumeLoader.itemLook.color
                                    roughness: 0.9
                                }
                            }
                        }

                        Model {
                            source: "#Rectangle"
                            z: 1.1
                            scale: Qt.vector3d(volumeLoader.itemLook.w / 100, volumeLoader.itemLook.h / 100, 1)
                            materials: PrincipledMaterial {
                                lighting: PrincipledMaterial.NoLighting
                                baseColorMap: Texture {
                                    sourceItem: SpineFace {
                                        width: volumeLoader.itemLook.w
                                        height: volumeLoader.itemLook.h
                                        book: volumeLoader.itemBook
                                        look: volumeLoader.itemLook
                                        themeObj: shelf.themeObj
                                        revealed: volumeLoader.lifted
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    Flickable {
        id: shelfScroll

        width: parent.width
        height: shelf.shelfHeight
        contentWidth: shelf.layout.contentWidth
        contentHeight: height
        flickableDirection: Flickable.HorizontalFlick
        boundsBehavior: Flickable.StopAtBounds
        clip: true

        WheelHandler {
            target: null
            onWheel: event => {
                var delta = event.pixelDelta.x || event.pixelDelta.y || (event.angleDelta.x || event.angleDelta.y) / 2;
                if (delta !== 0)
                    shelfScroll.contentX = Math.max(0, Math.min(shelfScroll.contentWidth - shelfScroll.width, shelfScroll.contentX - delta));
            }
        }

        Repeater {
            model: shelf.layout.labels

            delegate: Rectangle {
                id: categoryPlate

                required property var modelData
                x: modelData.x + height / 2 - width / 2
                y: shelf.plankY + Look.PLANK_H - width / 2 - height / 2
                width: categoryLabel.implicitWidth + 16
                height: categoryLabel.implicitHeight + 11
                rotation: -90
                radius: 2
                color: Qt.alpha(shelf.themeObj.bg_light, 0.52)
                border.color: Qt.alpha(shelf.themeObj.accent, 0.28)

                Row {
                    id: categoryLabel
                    anchors.centerIn: parent
                    spacing: 7

                    Text {
                        text: categoryPlate.modelData.glyph || ""
                        color: shelf.themeObj.accent
                        font.family: "FiraCode Nerd Font"
                        font.pixelSize: 12
                    }

                    Text {
                        text: categoryPlate.modelData.text
                        textFormat: Text.PlainText
                        color: shelf.themeObj.fg
                        font.family: "FiraCode Nerd Font"
                        font.pixelSize: 12
                        font.weight: Font.Medium
                    }

                    Text {
                        text: categoryPlate.modelData.count
                        color: shelf.themeObj.secondary
                        font.family: "FiraCode Nerd Font"
                        font.pixelSize: 11
                    }
                }
            }
        }

        Bookend {
            visible: shelf.layout.items.length > 0
            x: shelf.layout.contentWidth - Look.PAD - 28
            y: shelf.plankY + Look.PLANK_H - 64
        }

        Repeater {
            model: shelf.layout.items

            delegate: MouseArea {
                id: hit
                required property var modelData
                x: modelData.x
                y: shelf.bookOffset + modelData.y - 12
                width: modelData.look.w
                height: modelData.look.h + 12
                hoverEnabled: true
                cursorShape: shelf.canSelect ? Qt.PointingHandCursor : Qt.ArrowCursor
                onEntered: shelf.hoveredBook = modelData.book.bookId
                onExited: if (shelf.hoveredBook === modelData.book.bookId)
                    shelf.hoveredBook = 0
                onClicked: if (shelf.canSelect)
                    shelf.bookSelected(modelData.book.bookId)
                Controls.ToolTip.visible: containsMouse && !shelfScroll.moving
                Controls.ToolTip.text: modelData.book.title
                Controls.ToolTip.delay: 500

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 2
                    visible: hit.modelData.book.bookId === shelf.currentBook
                    color: shelf.themeObj.accent
                }
            }
        }
    }

    Text {
        visible: shelf.matches.length === 0
        anchors.horizontalCenter: parent.horizontalCenter
        y: shelf.plankY / 2 - height / 2
        text: "No matching books"
        color: shelf.themeObj.secondary
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 11
    }

    Controls.TextField {
        id: searchField

        anchors.horizontalCenter: parent.horizontalCenter
        y: shelf.shelfHeight + 6
        width: Math.min(360, parent.width - 16)
        height: 28
        placeholderText: "Search books…"
        placeholderTextColor: shelf.themeObj.secondary
        color: shelf.themeObj.fg
        selectionColor: shelf.themeObj.accent
        selectedTextColor: shelf.themeObj.bg_dark
        font.family: "FiraCode Nerd Font"
        font.pixelSize: 11
        leftPadding: 9
        selectByMouse: true
        onTextChanged: {
            shelfScroll.cancelFlick();
            shelfScroll.contentX = 0;
            shelf.hoveredBook = 0;
        }
        onAccepted: {
            if (shelf.canSelect && shelf.matches.length > 0)
                shelf.bookSelected(shelf.matches[0].bookId);
        }
        Keys.onEscapePressed: event => {
            shelf.searchDismissed();
            event.accepted = true;
        }

        background: Rectangle {
            color: shelf.themeObj.bg_dark
            border.color: Qt.alpha(shelf.themeObj.accent, searchField.activeFocus ? 0.7 : 0.3)
        }
    }
}
