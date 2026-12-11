import QtQuick
import QtQuick.Controls
import QtQuick3D
import "look.js" as Look

// The taken-down book, in real 3D (QtQuick3D). Choreography ports gloss
// BookOpen.tsx: the book tips out of the shelf edge-on (spine toward the
// viewer), swings to centre turning through front cover and page edges,
// lands facing the viewer, then the front cover hinges 180 degrees around
// the spine revealing the endpaper; the 2D details overlay fades in on the
// right page. Closing reverses the flight back into the shelf gap.
//
// Camera calibration: at z=0, 1 world unit = 1 screen px (fov derived
// from the view height at distance 1000), so the flight starts exactly
// at the clicked spine's rect and scales up as it approaches.
Item {
    id: root

    required property var themeObj
    property var book: null
    property var look: null
    property var categories: []
    property bool vertical: false
    property bool favState: false
    // Placeholder spine painted before the first book opens, so the spine
    // texture item has content from the first layer capture.
    readonly property var dummyBook: ({
            "title": "",
            "author": "",
            "category": "",
            "id": "",
            "pages": 0,
            "sizeBytes": 0
        })
    readonly property var dummyLook: ({
            "color": "#5d5a55",
            "fg": "#f6efe2",
            "light": false,
            "style": "bands",
            "w": 35,
            "h": 150,
            "minutes": 10
        })
    property bool busy: false
    property bool isOpen: false

    readonly property real startZ: -170
    readonly property real coverH: Math.max(190, Math.min(340, root.height - 96))
    readonly property real coverW: Math.min(coverH / 1.42, root.width * 0.4)
    readonly property real thick: look ? Math.max(16, Math.min(58, look.w / look.h * coverH)) : 28
    readonly property real fovDeg: 2 * Math.atan(root.height / 2000) * 180 / Math.PI
    readonly property string ink: look ? (look.style === "foil" ? "#ecd391" : look.fg) : "#f6efe2"

    property real bookX: 0
    property real bookY: 0
    property real bookZ: 0
    property real bookRotY: 90
    property real bookRotX: 0
    property real bookRotZ: 0
    property real bookScale: 1
    property real coverRotY: 0
    property real detailsOpacity: 0
    property real srcBX: 0
    property real srcBY: 0
    property real srcScale: 1
    // Final bookX for the opened spread, computed in openBook from the
    // predicted open card size. (Animation `to` values are captured when
    // the whole sequence starts, when the card is still closed-width.)
    property real finalBookX: 0

    property bool converseBusy: false
    property string converseError: ""

    signal readRequested(var book)
    signal converseRequested(var book)
    signal favToggled(var book)
    signal categoryChanged(var book, string category)
    signal closed

    Connections {
        target: root
        function onBookChanged() {
            favState = !!(root.book && root.book.favorite);
            const idx = root.categories ? root.categories.indexOf(root.book ? root.book.category : "") : -1;
            catCombo.currentIndex = Math.max(0, idx);
        }
    }

    function openBook(b, lk, rect) {
        book = b;
        look = lk;
        const faceH = rect.zrot ? rect.w : rect.h;
        const cx = rect.x + rect.w / 2;
        const cy = rect.y + rect.h / 2;
        srcBX = cx - root.width / 2;
        srcBY = -(cy - root.height / 2);
        srcScale = faceH / (coverH * 1000 / (1000 - startZ));
        const predH = Math.max(190, Math.min(340, (rect.openH || root.height) - 96));
        const predW = Math.min(predH / 1.42, (rect.openW || root.width) * 0.4);
        finalBookX = predW * 0.5;
        bookX = srcBX;
        bookY = srcBY;
        bookZ = startZ;
        bookRotY = 90;
        bookRotX = 0;
        vertical = !!rect.zrot;
        bookRotZ = vertical ? -90 : 0;
        bookScale = srcScale;
        coverRotY = 0;
        detailsOpacity = 0;
        visible = true;
        isOpen = true;
        busy = true;
        // Force texture re-capture after bindings settle: sourceItem
        // snapshots can freeze on the pre-book (dummy) frame.
        recaptureTimer.restart();
        openAnim.restart();
    }

    function closeBook() {
        if (!isOpen || busy)
            return;
        busy = true;
        exitAnim.restart();
    }

    visible: false

    Timer {
        id: recaptureTimer
        interval: 80
        onTriggered: {
            coverTex.sourceItem = null;
            coverTex.sourceItem = coverTexItem;
            spineTex.sourceItem = null;
            spineTex.sourceItem = spineTexItem;
            endpaperTex.sourceItem = null;
            endpaperTex.sourceItem = endpaperTexItem;
            insideTex.sourceItem = null;
            insideTex.sourceItem = insideTexItem;
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: root.isOpen && !root.busy
        onClicked: root.closeBook()
    }

    // --- Texture sources (rendered items, captured into 3D textures) ---

    Item {
        id: spineTexItem
        width: 120
        height: 360
        visible: false
        layer.enabled: true

        Loader {
            anchors.fill: parent
            active: root.book !== null && root.look !== null
            sourceComponent: Component {
                SpineFace {
                    book: root.book
                    look: root.look
                    themeObj: root.themeObj
                    flipText: root.vertical
                }
            }
        }
    }

    Item {
        id: coverTexItem
        width: 440
        height: 625
        visible: false
        layer.enabled: true

        Rectangle {
            anchors.fill: parent
            color: root.look ? root.look.color : "#5d5a55"
        }

        Rectangle {
            anchors.fill: parent
            anchors.margins: 16
            color: "transparent"
            border.width: 2
            border.color: Qt.alpha(root.ink, 0.55)
        }

        Rectangle {
            anchors.fill: parent
            anchors.margins: 23
            color: "transparent"
            border.width: 1
            border.color: Qt.alpha(root.ink, 0.4)
        }

        // Matted first-page artwork, or a typographic plate when none exists.
        Item {
            x: 36
            y: 34
            width: parent.width - 72
            height: 300

            Rectangle {
                anchors.fill: parent
                color: "#efe8d8"
            }

            Image {
                anchors.fill: parent
                anchors.margins: 10
                source: root.book && root.book.cover ? "file://" + root.book.cover : ""
                asynchronous: false
                fillMode: Image.PreserveAspectFit
                smooth: true
            }

            Column {
                anchors.centerIn: parent
                width: parent.width * 0.8
                spacing: 12
                visible: !(root.book && root.book.cover)

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.book ? root.book.category : ""
                    color: "#8a7c62"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 20
                }

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.book ? root.book.title : ""
                    color: "#4a4234"
                    font.family: "Noto Serif"
                    font.pixelSize: 40
                    wrapMode: Text.Wrap
                }
            }
        }

        Text {
            x: 30
            y: 362
            text: root.book && root.book.cover ? root.book.category : ""
            color: root.ink
            opacity: 0.85
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 20
        }

        Text {
            x: 30
            y: 396
            width: parent.width - 60
            height: 150
            text: root.book && root.book.cover ? root.book.title : ""
            color: root.ink
            font.family: "Noto Serif"
            font.pixelSize: 46
            wrapMode: Text.Wrap
            maximumLineCount: 3
            clip: true
        }

        Text {
            x: 30
            y: parent.height - 62
            width: parent.width - 60
            text: root.book ? root.book.author : ""
            color: root.ink
            opacity: 0.9
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 22
            elide: Text.ElideRight
        }
    }

    Item {
        id: endpaperTexItem
        width: 440
        height: 625
        visible: false
        layer.enabled: true

        // Dark reading page: the 2D details overlay carries the text.
        Rectangle {
            anchors.fill: parent
            color: root.themeObj.bg_dark
            border.width: 2
            border.color: Qt.alpha(root.themeObj.fg, 0.25)
        }
    }

    // Inside-cover texture, shown on the thin cube's back face after the
    // cover swings open (cube back-face UVs read correctly from behind).
    Item {
        id: insideTexItem
        width: 440
        height: 625
        visible: false
        layer.enabled: true

        Rectangle {
            anchors.fill: parent
            color: "#e7ddc4"
        }

        Canvas {
            anchors.fill: parent
            Component.onCompleted: requestPaint()

            onPaint: {
                const ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);
                ctx.fillStyle = "rgba(122,102,66,0.16)";
                for (let y = 8; y < height; y += 16) {
                    for (let x = 8; x < width; x += 16) {
                        ctx.beginPath();
                        ctx.arc(x, y, 1.6, 0, 6.2832);
                        ctx.fill();
                    }
                }
            }
        }

        // Cover art as the full-bleed inside-cover background; the title
        // card below sits above it. Source-gated only (no visibility
        // binding, which freezes out of layer texture captures).
        Image {
            anchors.fill: parent
            source: root.book && root.book.cover ? "file://" + root.book.cover : ""
            asynchronous: false
            fillMode: Image.PreserveAspectCrop
            smooth: true
        }

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            y: root.book && root.book.cover ? 300 : 175
            width: parent.width * 0.8
            height: root.book && root.book.cover ? 285 : 275
            color: "#f4eedd"
            border.width: 2
            border.color: "#a8905f"

            Rectangle {
                anchors.fill: parent
                anchors.margins: 10
                color: "transparent"
                border.width: 1
                border.color: "#a8905f"
            }

            Column {
                anchors.centerIn: parent
                width: parent.width * 0.86
                spacing: 10

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.book ? root.book.category : ""
                    color: "#8a7c62"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 20
                }

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.book ? root.book.title : ""
                    color: "#6a5c42"
                    font.family: "Noto Serif"
                    font.pixelSize: 25
                    lineHeight: 1.12
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    clip: true
                }

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: root.book ? (root.book.author || "") : ""
                    color: "#7a6c54"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 19
                }

                Text {
                    width: parent.width
                    horizontalAlignment: Text.AlignHCenter
                    text: "◆"
                    color: "#a8905f"
                    font.pixelSize: 16
                }
            }
        }
    }

    Item {
        id: pageEdgeItem
        width: 256
        height: 256
        visible: false
        layer.enabled: true

        Rectangle {
            anchors.fill: parent
            color: "#e9e1ca"
        }

        Canvas {
            anchors.fill: parent
            Component.onCompleted: requestPaint()

            onPaint: {
                const ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);
                ctx.strokeStyle = "rgba(120,100,60,0.13)";
                ctx.lineWidth = 1;
                for (let y = 1; y < height; y += 4) {
                    ctx.beginPath();
                    ctx.moveTo(0, y);
                    ctx.lineTo(width, y);
                    ctx.stroke();
                }
            }
        }
    }

    Texture {
        id: spineTex
        sourceItem: spineTexItem
    }
    Texture {
        id: coverTex
        sourceItem: coverTexItem
    }
    Texture {
        id: endpaperTex
        sourceItem: endpaperTexItem
    }
    Texture {
        id: insideTex
        sourceItem: insideTexItem
    }
    Texture {
        id: pageEdgeTex
        sourceItem: pageEdgeItem
    }

    // --- The 3D scene ---

    View3D {
        anchors.fill: parent
        camera: cam
        environment: SceneEnvironment {
            backgroundMode: SceneEnvironment.Transparent
            antialiasingMode: SceneEnvironment.MSAA
            antialiasingQuality: SceneEnvironment.High
        }

        PerspectiveCamera {
            id: cam
            position: Qt.vector3d(0, 0, 1000)
            fieldOfView: root.fovDeg
            clipNear: 10
            clipFar: 4000
        }

        DirectionalLight {
            eulerRotation.x: -38
            eulerRotation.y: -32
            brightness: 1.0
        }

        DirectionalLight {
            eulerRotation.x: -12
            eulerRotation.y: 140
            brightness: 0.35
        }

        // Spine fill: lights the -x face that starts the flight.
        DirectionalLight {
            eulerRotation.y: -90
            brightness: 0.85
        }

        // Camera fill so front faces never go flat dark.
        DirectionalLight {
            brightness: 0.22
        }

        // Flip pivot: Z rotation here happens in the screen plane around
        // the book centre, independent of the book's own Y rotation. In
        // vertical mode the book starts lying horizontal (-90, matching
        // the shelf spine) and flips upright before the flight resumes.
        Node {
            id: flipNode
            position: Qt.vector3d(root.bookX, root.bookY, 0)
            eulerRotation.z: root.bookRotZ

            Node {
                id: book3d
                position: Qt.vector3d(0, 0, root.bookZ)
                eulerRotation.x: root.bookRotX
                eulerRotation.y: root.bookRotY
                scale: Qt.vector3d(root.bookScale, root.bookScale, root.bookScale)

                Model {
                    source: "#Cube"
                    position: Qt.vector3d(1.5, 0, -1)
                    scale: Qt.vector3d((root.coverW - 3) / 100, (root.coverH - 3) / 100, (root.thick - 4) / 100)
                    materials: [
                        PrincipledMaterial {
                            baseColorMap: pageEdgeTex
                            roughness: 1.0
                        }
                    ]
                }

                Model {
                    source: "#Rectangle"
                    position: Qt.vector3d(1.5, 0, root.thick / 2 - 2.2)
                    scale: Qt.vector3d((root.coverW - 6) / 100, (root.coverH - 6) / 100, 1)
                    materials: [
                        PrincipledMaterial {
                            baseColorMap: endpaperTex
                            roughness: 0.95
                        }
                    ]
                }

                Model {
                    source: "#Cube"
                    position: Qt.vector3d(0, 0, -root.thick / 2 + 0.9)
                    scale: Qt.vector3d(root.coverW / 100, root.coverH / 100, 0.018)
                    materials: [
                        PrincipledMaterial {
                            baseColor: root.look ? Qt.darker(root.look.color, 1.3) : "#444444"
                            roughness: 0.9
                        }
                    ]
                }

                Model {
                    source: "#Rectangle"
                    position: Qt.vector3d(-root.coverW / 2 + 0.6, 0, 0)
                    eulerRotation.y: -90
                    scale: Qt.vector3d(root.thick / 100, root.coverH / 100, 1)
                    materials: [
                        PrincipledMaterial {
                            baseColorMap: spineTex
                            roughness: 0.9
                        }
                    ]
                }

                Node {
                    id: coverPivot
                    position: Qt.vector3d(-root.coverW / 2, 0, root.thick / 2 - 0.4)
                    eulerRotation.y: root.coverRotY

                    Model {
                        source: "#Rectangle"
                        position: Qt.vector3d(root.coverW / 2, 0, 1.6)
                        scale: Qt.vector3d(root.coverW / 100, root.coverH / 100, 1)
                        materials: [
                            PrincipledMaterial {
                                baseColorMap: coverTex
                                roughness: 0.8
                            }
                        ]
                    }

                    Model {
                        source: "#Cube"
                        position: Qt.vector3d(root.coverW / 2, 0, -1.2)
                        scale: Qt.vector3d(root.coverW / 100, root.coverH / 100, 0.012)
                        materials: [
                            PrincipledMaterial {
                                baseColorMap: insideTex
                                roughness: 0.95
                            }
                        ]
                    }

                    Model {
                        source: "#Cube"
                        position: Qt.vector3d(root.coverW / 2, 0, 0)
                        scale: Qt.vector3d(root.coverW / 100, root.coverH / 100, 0.018)
                        materials: [
                            PrincipledMaterial {
                                baseColor: root.look ? Qt.darker(root.look.color, 1.25) : "#444444"
                                roughness: 0.9
                            }
                        ]
                    }
                }
            }
        }
    }

    // Details on the right page, revealed as the cover opens.
    Item {
        id: details
        anchors.centerIn: parent
        anchors.horizontalCenterOffset: root.coverW * 0.5
        width: root.coverW * 0.88
        height: root.coverH * 0.86
        opacity: root.detailsOpacity
        visible: root.detailsOpacity > 0.02

        Column {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            spacing: 10

            Row {
                width: parent.width
                height: 24
                spacing: 8

                ComboBox {
                    id: catCombo
                    width: parent.width * 0.7
                    height: 20
                    model: root.categories
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 9
                    onActivated: index => {
                        const c = textAt(index);
                        if (c && root.book && c !== root.book.category)
                            root.categoryChanged(root.book, c);
                    }

                    background: Rectangle {
                        color: "#2a2b26"
                        border.width: 1
                        border.color: "#6a5f4a"
                        radius: 0
                    }

                    contentItem: Text {
                        leftPadding: 7
                        rightPadding: 20
                        text: catCombo.displayText
                        color: "#e8dfc8"
                        font.family: "FiraCode Nerd Font"
                        font.pixelSize: 9
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }

                    indicator: Text {
                        x: catCombo.width - width - 8
                        anchors.verticalCenter: parent.verticalCenter
                        text: "▾"
                        color: "#b8ab8d"
                        font.pixelSize: 12
                    }

                    popup: Popup {
                        y: catCombo.height
                        width: catCombo.width
                        implicitHeight: Math.min(contentItem.contentHeight + 2, 224)
                        padding: 0

                        background: Rectangle {
                            color: "#23241f"
                            border.width: 1
                            border.color: "#6a5f4a"
                            radius: 0
                        }

                        contentItem: ListView {
                            clip: true
                            implicitHeight: contentHeight
                            model: catCombo.popup.visible ? catCombo.model : null
                            currentIndex: catCombo.highlightedIndex

                            ScrollIndicator.vertical: ScrollIndicator {}

                            delegate: ItemDelegate {
                                width: parent.width
                                text: modelData
                                font.family: "FiraCode Nerd Font"
                                font.pixelSize: 10

                                contentItem: Text {
                                    leftPadding: 8
                                    text: modelData
                                    color: "#e8dfc8"
                                    font.family: "FiraCode Nerd Font"
                                    font.pixelSize: 10
                                    verticalAlignment: Text.AlignVCenter
                                    elide: Text.ElideRight
                                }

                                background: Rectangle {
                                    color: parent.hovered || parent.highlighted ? Qt.rgba(0.85, 0.79, 0.53, 0.16) : "transparent"
                                }
                            }
                        }
                    }
                }

                Item {
                    width: 24
                    height: 24

                    Text {
                        anchors.centerIn: parent
                        text: root.favState ? "★" : "☆"
                        color: root.favState ? root.themeObj.accent : "#8a7c62"
                        font.family: "FiraCode Nerd Font"
                        font.pixelSize: 20
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (!root.book)
                                return;
                            root.favState = !root.favState;
                            root.book.favorite = root.favState;
                            root.favToggled(root.book);
                        }
                    }
                }
            }

            Text {
                width: parent.width
                text: root.book ? root.book.title : ""
                color: "#f2ead8"
                font.family: "Noto Serif"
                font.pixelSize: root.coverW > 170 ? 19 : 13
                lineHeight: 1.08
                wrapMode: Text.Wrap
                maximumLineCount: 4
                clip: true
            }

            Text {
                visible: root.book && root.book.author !== ""
                width: parent.width
                text: root.book ? root.book.author : ""
                color: "#d8cdb2"
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 12
                wrapMode: Text.Wrap
            }

            Text {
                width: parent.width
                text: root.book ? ((root.book.pages > 0 ? root.book.pages + " pages" : "pages unknown") + " · " + Look.humanSize(root.book.sizeBytes)) : ""
                color: "#9a8f78"
                font.family: "FiraCode Nerd Font"
                font.pixelSize: 10
                lineHeight: 1.35
                wrapMode: Text.Wrap
                maximumLineCount: 2
            }
        }

        Text {
            visible: root.converseError !== ""
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: actions.top
            anchors.bottomMargin: 6
            text: root.converseError
            textFormat: Text.PlainText
            color: "#f3ad9c"
            font.family: "FiraCode Nerd Font"
            font.pixelSize: 10
            elide: Text.ElideRight
        }

        Row {
            id: actions

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 30
            spacing: 6

            Rectangle {
                width: (actions.width - actions.spacing) / 2
                height: parent.height
                color: "#ece3cb"

                Text {
                    anchors.centerIn: parent
                    text: "Start reading"
                    color: "#26221c"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 10
                    font.bold: true
                }

                MouseArea {
                    anchors.fill: parent
                    enabled: root.detailsOpacity > 0.6
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.readRequested(root.book);
                        root.closeBook();
                    }
                }
            }

            Rectangle {
                width: (actions.width - actions.spacing) / 2
                height: parent.height
                color: converseHover.containsMouse ? "#443828" : "#2a2b26"
                border.width: 1
                border.color: "#6a5f4a"

                Text {
                    anchors.centerIn: parent
                    text: root.converseBusy ? "Opening…" : "Converse"
                    color: "#ece3cb"
                    font.family: "FiraCode Nerd Font"
                    font.pixelSize: 10
                    font.bold: true
                }

                MouseArea {
                    id: converseHover

                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: root.detailsOpacity > 0.6 && !root.busy && !root.converseBusy
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.converseRequested(root.book)
                }
            }
        }
    }

    SequentialAnimation {
        id: openAnim

        onFinished: root.busy = false

        // Vertical shelf: slide horizontal to the centre first, then flip.
        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "bookX"
                to: root.vertical ? 0 : root.srcBX
                duration: root.vertical ? 380 : 0
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookY"
                to: root.vertical ? 0 : root.srcBY
                duration: root.vertical ? 380 : 0
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookScale"
                to: root.vertical ? root.srcScale * 1.15 : root.srcScale
                duration: root.vertical ? 380 : 0
                easing.type: Easing.InOutCubic
            }
        }

        // Flip fully upright at the centre. Shrinks slightly while turning
        // so it does not tower over the shelf.
        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "bookRotZ"
                to: 0
                duration: root.vertical ? 340 : 0
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookScale"
                to: root.srcScale * 0.72
                duration: root.vertical ? 340 : 0
                easing.type: Easing.OutCubic
            }
        }

        PauseAnimation {
            duration: root.vertical ? 40 : 0
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "bookZ"
                to: -80
                duration: 180
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotY"
                to: 72
                duration: 180
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookScale"
                to: root.srcScale * 1.05
                duration: 180
                easing.type: Easing.OutCubic
            }
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "bookX"
                to: 0
                duration: 720
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookY"
                to: 0
                duration: 720
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookZ"
                to: 38
                duration: 720
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotY"
                to: 30
                duration: 720
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotX"
                to: -6
                duration: 720
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookScale"
                to: 1.03
                duration: 720
                easing.type: Easing.InOutCubic
            }
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "bookRotY"
                to: 22
                duration: 240
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotX"
                to: -5
                duration: 240
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookZ"
                to: 10
                duration: 240
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookScale"
                to: 1
                duration: 240
                easing.type: Easing.OutCubic
            }
        }

        PauseAnimation {
            duration: 350
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "bookX"
                to: root.finalBookX
                duration: 640
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotY"
                to: 0
                duration: 640
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotX"
                to: 0
                duration: 640
                easing.type: Easing.InOutCubic
            }

            SequentialAnimation {
                PauseAnimation {
                    duration: 90
                }
                NumberAnimation {
                    target: root
                    property: "coverRotY"
                    to: -168
                    duration: 640
                    easing.type: Easing.InOutCubic
                }
            }
        }

        SequentialAnimation {
            PauseAnimation {
                duration: 350
            }
            NumberAnimation {
                target: root
                property: "detailsOpacity"
                to: 1
                duration: 300
            }
        }
    }

    SequentialAnimation {
        id: exitAnim

        onFinished: {
            root.busy = false;
            root.isOpen = false;
            root.visible = false;
            root.closed();
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "detailsOpacity"
                to: 0
                duration: 180
            }
            NumberAnimation {
                target: root
                property: "bookRotY"
                to: 22
                duration: 520
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotX"
                to: -5
                duration: 520
                easing.type: Easing.InOutCubic
            }

            SequentialAnimation {
                PauseAnimation {
                    duration: 60
                }
                NumberAnimation {
                    target: root
                    property: "coverRotY"
                    to: 0
                    duration: 520
                    easing.type: Easing.InOutCubic
                }
            }
        }

        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "bookX"
                to: root.vertical ? 0 : root.srcBX
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookY"
                to: root.vertical ? 0 : root.srcBY
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookZ"
                to: -80
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotY"
                to: 68
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotX"
                to: -4
                duration: 620
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookScale"
                to: root.srcScale * 1.05
                duration: 620
                easing.type: Easing.InOutCubic
            }
        }

        // Vertical shelf: at the centre, flip sideways before going home.
        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "bookRotZ"
                to: root.vertical ? -90 : 0
                duration: root.vertical ? 300 : 0
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookScale"
                to: root.vertical ? root.srcScale * 0.72 : root.srcScale * 1.05
                duration: root.vertical ? 300 : 0
                easing.type: Easing.OutCubic
            }
        }

        // Slide horizontal home (vertical), or settle into the slot.
        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "bookX"
                to: root.srcBX
                duration: root.vertical ? 380 : 200
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookY"
                to: root.srcBY
                duration: root.vertical ? 380 : 200
                easing.type: Easing.InOutCubic
            }
            NumberAnimation {
                target: root
                property: "bookZ"
                to: root.startZ
                duration: root.vertical ? 380 : 200
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotY"
                to: 90
                duration: root.vertical ? 380 : 200
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookRotX"
                to: 0
                duration: root.vertical ? 380 : 200
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: root
                property: "bookScale"
                to: root.srcScale
                duration: root.vertical ? 380 : 200
                easing.type: Easing.OutCubic
            }
        }
    }
}
