.pragma library

var PEEK = 8;
var SHRINK = 0.03;
var VISIBLE = 3;
var FADE = 0.55;

function groupKeyFor(row) {
    return String(row.groupKey || row.source || row.app || "?");
}

function compute(rows, opts) {
    var expanded = !!opts.expanded;
    var gap = opts.gap || 6;
    var deckGap = opts.deckGap || 10;
    var heightOf = opts.heightOf || function () { return 64; };
    var widthOf = opts.widthOf || function () { return 280; };
    var order = [];
    var byKey = {};

    for (var i = 0; i < rows.length; i++) {
        var key = groupKeyFor(rows[i]);
        if (!byKey[key]) {
            byKey[key] = { key: key, rows: [] };
            order.push(key);
        }
        byKey[key].rows.push(rows[i]);
    }

    var decks = order.map(function (key) { return byKey[key]; });
    var placements = {};
    var y = 0;
    var maxWidth = 0;

    for (var k = 0; k < decks.length; k++) {
        var items = decks[k].rows;
        var open = expanded && (opts.openDeck === undefined || opts.openDeck === decks[k].key);
        var deckTop = y;
        var frontHeight = heightOf(items[0].key);
        var frontWidth = widthOf(items[0].key);

        for (var r = 0; r < items.length; r++) {
            var item = items[r];
            if (open) {
                var height = heightOf(item.key);
                var width = widthOf(item.key);
                placements[item.key] = {
                    y: y,
                    scale: 1,
                    opacity: 1,
                    z: 1000 - r,
                    front: r === 0,
                    hidden: false,
                    height: height,
                    width: width
                };
                if (width > maxWidth)
                    maxWidth = width;
                y += height + gap;
            } else {
                var drawn = r < VISIBLE;
                placements[item.key] = {
                    height: frontHeight,
                    width: frontWidth,
                    y: deckTop + r * PEEK,
                    scale: Math.max(0.76, 1 - r * SHRINK),
                    opacity: r === 0 ? 1 : (drawn ? (r === VISIBLE - 1 ? FADE : 0.85) : 0),
                    z: 1000 - r,
                    front: r === 0,
                    hidden: !drawn
                };
                if (drawn && frontWidth > maxWidth)
                    maxWidth = frontWidth;
            }
        }

        if (!open)
            y = deckTop + frontHeight + Math.min(items.length - 1, VISIBLE - 1) * PEEK;
        else
            y -= gap;

        if (k < decks.length - 1)
            y += deckGap;
    }

    return {
        decks: decks,
        placements: placements,
        height: Math.max(0, y),
        width: maxWidth
    };
}
