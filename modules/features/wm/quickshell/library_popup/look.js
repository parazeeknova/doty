.pragma library

// Spine looks and shelf placement, ported from gloss lib/library.ts:
// a book's colour, thickness and height are derived from its id, so the
// same PDF always looks the same. Category is the Library subfolder; known
// folder names borrow the matching gloss topic cloth palette, unknown
// folders hash into the same palette pool.

const SHADES = {
    ai: ["#5b4a9e", "#7a68bf", "#3b2f6e", "#a597d6"],
    programming: ["#2f4f8f", "#4a6fb3", "#1d3263", "#8aa6d8"],
    infra: ["#6b6a2a", "#8b8a43", "#4a491a", "#bdbb7f"],
    data: ["#2a6f8a", "#4a90a8", "#1a4c60", "#8fc0d0"],
    security: ["#3d4a52", "#5b6a73", "#262f35", "#9aa8b0"],
    tech: ["#3e6c9e", "#5e8cbe", "#284b70", "#a3c2e2"],
    design: ["#c0603a", "#d9805a", "#8f4224", "#efb698"],
    product: ["#8a5a9e", "#a87abb", "#62406f", "#cfb0dc"],
    startups: ["#a43848", "#c65767", "#782333", "#e39aa5"],
    business: ["#7a5230", "#9a7050", "#563820", "#c9a585"],
    work: ["#7a4b32", "#9a6a4e", "#563220", "#c9a088"],
    economics: ["#40705a", "#5f9078", "#2a4e3e", "#a0c8b4"],
    money: ["#8a7a20", "#a89838", "#5f5410", "#d6ca82"],
    science: ["#3a6b45", "#5a8d5e", "#274a30", "#9cc29a"],
    health: ["#b5485e", "#cf6a7e", "#86303f", "#eda9b6"],
    mind: ["#4c5fa8", "#6c7ec4", "#33427a", "#aab6e6"],
    climate: ["#4f7f3a", "#6f9f55", "#355a25", "#aed096"],
    philosophy: ["#5e4b7a", "#7c6a99", "#3f3154", "#b9acd0"],
    history: ["#8c5a2b", "#aa7745", "#633e1a", "#d9b48a"],
    politics: ["#9a3a2e", "#b85a4c", "#6e261d", "#e0a196"],
    culture: ["#b0447e", "#c9669a", "#82305b", "#e8a9cb"],
    writing: ["#b0502d", "#cc7147", "#86381c", "#e6a580"],
    learning: ["#2c7a76", "#4c9b94", "#1c5654", "#8cc4bd"],
    living: ["#b0841f", "#cda03a", "#835f15", "#e5c97a"],
    unsorted: ["#5d5a55", "#7b776f", "#3f3d39", "#aaa59b"]
};
const POOL = Object.keys(SHADES).filter(k => k !== "unsorted").map(k => SHADES[k]);
const STYLES = ["bands", "label", "sans", "foil"];
// [pattern, palette key] checked in order against the lowercased folder name.
const ALIASES = [[/\bai\b|machine learning|artificial/, "ai"], [/programming|coding|software|\bcode\b|rust|python|javascript|golang/, "programming"], [/infra|cloud|devops|systems|database/, "infra"], [/data|statistics|analytics/, "data"], [/security|privacy|crypt/, "security"], [/design|\bux\b|typograph/, "design"], [/startup/, "startups"], [/business|management|marketing/, "business"], [/career|\bwork\b/, "work"], [/econom/, "economics"], [/financ|money|invest/, "money"], [/science|physics|biolog|chem|maths|\bmath\b|space/, "science"], [/health|medic|fitness|sleep/, "health"], [/psych|mind|neuro|behavio/, "mind"], [/climate|energy|environment/, "climate"], [/philosoph|ethic|religion/, "philosophy"], [/histor|biograph/, "history"], [/politic|societ|\blaw\b/, "politics"], [/culture|\bart\b|film|music/, "culture"], [/writ|language|story/, "writing"], [/learn|education|study|school/, "learning"], [/living|\bfood\b|travel|life/, "living"], [/tech|internet/, "tech"]];

function hash(s) {
    let h = 2166136261;
    for (let i = 0; i < s.length; i++) {
        h ^= s.charCodeAt(i);
        h = Math.imul(h, 16777619);
    }
    return h >>> 0;
}

function rng(seed) {
    let a = seed || 1;
    return function () {
        a |= 0;
        a = (a + 0x6d2b79f5) | 0;
        let t = Math.imul(a ^ (a >>> 15), 1 | a);
        t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
}

function luminance(hex) {
    const n = parseInt(hex.slice(1), 16);
    const parts = [(n >> 16) & 255, (n >> 8) & 255, n & 255].map(v => {
        const c = v / 255;
        return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
    });
    return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2];
}

function clamp(v, lo, hi) {
    return Math.max(lo, Math.min(hi, v));
}

const POOL_KEYS = Object.keys(SHADES).filter(k => k !== "unsorted");

function topicFor(category) {
    const name = (category || "").toLowerCase();
    if (name === "unsorted" || name === "")
        return {
            key: "unsorted",
            shades: SHADES.unsorted
        };
    if (SHADES[name])
        return {
            key: name,
            shades: SHADES[name]
        };
    for (let i = 0; i < ALIASES.length; i++) {
        if (ALIASES[i][0].test(name))
            return {
                key: ALIASES[i][1],
                shades: SHADES[ALIASES[i][1]]
            };
    }
    const key = POOL_KEYS[hash(name) % POOL_KEYS.length];
    return {
        key: key,
        shades: SHADES[key]
    };
}

function shadesFor(category) {
    return topicFor(category).shades;
}

// Per-topic glyphs from FiraCode Nerd Font (Font Awesome set), matching
// the icon font the rest of the shell uses.
const GLYPHS = {
    ai: "\uf2db",
    programming: "\uf121",
    infra: "\uf233",
    data: "\uf080",
    security: "\uf132",
    tech: "\uf109",
    design: "\uf1fc",
    product: "\uf275",
    startups: "\uf135",
    business: "\uf0b1",
    work: "\uf0f2",
    economics: "\uf201",
    money: "\uf155",
    science: "\uf0c3",
    health: "\uf004",
    mind: "\uf0eb",
    climate: "\uf06c",
    philosophy: "\uf186",
    history: "\uf19c",
    politics: "\uf24e",
    culture: "\uf001",
    writing: "\uf040",
    learning: "\uf19d",
    living: "\uf015",
    unsorted: "\uf128"
};

function glyphFor(category) {
    const key = topicFor(category).key;
    return GLYPHS[key] || GLYPHS.unsorted;
}

function minutesOf(book) {
    if (book.minutes > 0)
        return clamp(book.minutes, 3, 900);
    if (book.pages > 0)
        return clamp(book.pages * 2, 3, 900);
    return clamp(Math.round((book.sizeBytes || 0) / 90000), 3, 240);
}

function lookFor(book) {
    const r = rng(hash(book.id));
    const shades = shadesFor(book.category);
    const pick = r();
    const shadeIndex = pick < 0.38 ? 0 : pick < 0.7 ? 2 : pick < 0.88 ? 1 : 3;
    // A colour extracted from the first page overrides the topic cloth.
    const fromCover = typeof book.coverColor === "string" && book.coverColor !== "";
    const color = fromCover ? book.coverColor : shades[shadeIndex];
    const minutes = minutesOf(book);
    const light = fromCover ? luminance(color) > 0.3 : shadeIndex === 3 || luminance(color) > 0.3;
    const w = Math.round(clamp(16 + Math.sqrt(minutes) * 2.9, 26, 50));
    let style = STYLES[Math.floor(r() * STYLES.length)];
    if (style === "label" && w < 30)
        style = "bands";
    return {
        color: color,
        fg: light ? "#2a2520" : "#f6efe2",
        light: light,
        style: style,
        topic: topicFor(book.category).key,
        glyph: glyphFor(book.category),
        w: w,
        // Tall and varied: each book keeps its own height.
        h: Math.round(168 + r() * 58),
        minutes: minutes
    };
}

const PAD = 20;
const GAP = 3;
// Gap between one category's last book and the next category's label.
const GROUP_GAP = 14;
const AREA = 178;
const PLANK_H = 9;
// Category label plate height (row + padding, see shell.qml delegate).
const LABEL_H = 26;
// Gap between a label plate and its first book.
const LABEL_GAP = 4;
const PITCH = AREA + PLANK_H + LABEL_H + 8;

// Floating shelf: ONE row, never wrapping (the card is wide and the
// row scrolls horizontally). Each run keeps the tight tiling spacing:
// a vertical label strip first on the plank (26px of row flow, text
// rotated like a spine), its books after, GROUP_GAP between
// categories. contentWidth leaves room for the end bookend
// (12px gap + 28px canvas + PAD).
function layoutBooks(books) {
    const items = [];
    const labels = [];
    let maxH = 150;
    for (let i = 0; i < books.length; i++)
        maxH = Math.max(maxH, lookFor(books[i]).h);
    const area = maxH + 10;
    const pitch = area + PLANK_H + LABEL_H + 8;
    let x = PAD;
    let lastEnd = PAD;
    let i = 0;
    while (i < books.length) {
        const category = books[i].category;
        let runCount = 0;
        while (i + runCount < books.length && books[i + runCount].category === category)
            runCount++;
        labels.push({
            text: category,
            glyph: glyphFor(category),
            count: runCount,
            x: x,
            row: 0,
            // y is the horizontal plate top; the delegate rotates the
            // plate -90° and derives the plank bottom from it.
            y: area + PLANK_H - LABEL_H
        });
        x += LABEL_H + LABEL_GAP;
        while (i < books.length && books[i].category === category) {
            const book = books[i];
            const look = lookFor(book);
            items.push({
                book: book,
                look: look,
                x: x,
                y: area - look.h,
                row: 0
            });
            lastEnd = x + look.w;
            x = lastEnd + GAP;
            i++;
        }
        x += GROUP_GAP - GAP;
    }
    const rows = books.length ? 1 : 0;
    return {
        items: items,
        labels: labels,
        rows: rows,
        area: area,
        pitch: pitch,
        contentHeight: rows ? pitch : 0,
        contentWidth: rows ? lastEnd + 12 + 28 + PAD : 0
    };
}

// Fallback only; the column width derives from the longest book.
const VCOLW = 190;

// Tiling mode: the shelf turned 90 degrees. Books stack top to bottom
// in a single column (each spine rotated +90, base on a vertical plank
// at the left); the column scrolls vertically instead of wrapping.
// The delegate flips the face text so titles still read left to right.
function layoutBooksVertical(books) {
    const items = [];
    const labels = [];
    const colFills = [0];
    let maxH = 150;
    for (let i = 0; i < books.length; i++)
        maxH = Math.max(maxH, lookFor(books[i]).h);
    const colW = maxH + PLANK_H + 18;
    let y = 0;
    let i = 0;
    while (i < books.length) {
        const category = books[i].category;
        // Label first: plate at the head of the run (left edge flush
        // with the plank), books below it.
        let runCount = 0;
        while (i + runCount < books.length && books[i + runCount].category === category)
            runCount++;
        const labelY = y;
        labels.push({
            text: category,
            glyph: glyphFor(category),
            count: runCount,
            x: PAD + PLANK_H,
            y: labelY,
            row: 0
        });
        y = labelY + LABEL_H + LABEL_GAP;
        while (i < books.length && books[i].category === category) {
            const book = books[i];
            const look = lookFor(book);
            items.push({
                book: book,
                look: look,
                x: PAD + PLANK_H + 3,
                y: y,
                row: 0
            });
            y += look.w + GAP;
            colFills[0] = Math.max(colFills[0], y - GAP);
            i++;
        }
        // Separator before the next run's label.
        y = colFills[0] + GROUP_GAP;
    }
    const cols = books.length ? 1 : 0;
    return {
        items: items,
        labels: labels,
        cols: cols,
        colFills: books.length ? colFills : [],
        colW: colW,
        contentWidth: cols ? 2 * PAD + colW : 0,
        // Below the last book: 12px gap, the 24px-tall rotated
        // bookend, 10px margin.
        contentHeight: cols ? colFills[0] + 12 + 24 + 10 : 0
    };
}

function surname(author) {
    const parts = (author || "").trim().split(/\s+/).filter(p => p.length > 0);
    return parts.length ? parts[parts.length - 1] : "";
}

function humanSize(bytes) {
    if (!bytes || bytes <= 0)
        return "unknown size";
    if (bytes < 1024)
        return bytes + " B";
    if (bytes < 1024 * 1024)
        return Math.round(bytes / 1024) + " KB";
    return (bytes / (1024 * 1024)).toFixed(1) + " MB";
}
