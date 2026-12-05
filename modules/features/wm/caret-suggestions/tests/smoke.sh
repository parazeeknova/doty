#!/usr/bin/env bash
set -euo pipefail

if (($# != 5)); then
    echo "Usage: smoke.sh PATCHED_HYPRLAND DOTY_CARET NATIVE_FIXTURE BROWSER MODEL_DIR" >&2
    exit 2
fi

hyprland=$(realpath "$1")
caret=$(realpath "$2")
native=$(realpath "$3")
browser=$(realpath "$4")
model=$(realpath "$5")
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
parent_wayland=${WAYLAND_DISPLAY:?Run from an existing Wayland session}
if [[ $parent_wayland != /* ]]; then
    parent_wayland="${XDG_RUNTIME_DIR:?}/$parent_wayland"
fi
work=$(mktemp -d "${DOTY_CARET_TEST_TMPDIR:-/tmp}/dcs.XXXXXX")
mkdir -m 700 "$work/r" "$work/cache" "$work/cache/quickshell" "$work/state"
mkdir -p "$work/home/.cache/quickshell"
glass_state="$work/home/.cache/quickshell/glass_state"
printf 'false' >"$glass_state"
printf '%s\n' '{"bg_dark":"#170d23","bg_light":"#0080ff","fg":"#f3eef5","accent":"#ff00ff"}' >"$work/cache/quickshell/colors.json"
cp "$here/browser.html" "$work/browser.html"
printf 'Logs and screenshots at %s\n' "$work"

pids=()
cleanup() {
    if ((${#pids[@]})); then
        kill -TERM "${pids[@]}" 2>/dev/null || true
        wait "${pids[@]}" 2>/dev/null || true
    fi
}
trap cleanup EXIT

cat >"$work/hyprland.lua" <<'LUA'
hl.monitor({output = "", mode = "preferred", position = "auto", scale = "1"})
hl.config({
    debug = { disable_logs = false, enable_stdout_logs = true },
    animations = { enabled = false },
    misc = { disable_hyprland_logo = true, disable_splash_rendering = true },
    input = {
        ime_popup_prefer_above = true,
        ime_require_current_commit = true,
        ime_acknowledge_text_input = true
    }
})
LUA

# Keep runtime paths short enough for Hyprland's Unix IPC socket.
export XDG_RUNTIME_DIR=$work/r XDG_CACHE_HOME=$work/cache
env -u DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE HYPRLAND_NO_SD_VARS=1 HYPRLAND_NO_SD_TARGET=1 WAYLAND_DISPLAY="$parent_wayland" "$hyprland" --config "$work/hyprland.lua" >"$work/hyprland.log" 2>&1 &
pids+=("$!")

until_ok() {
    local check
    for ((check = 0; check < 100; check++)); do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep .08
    done
    printf 'Timed out waiting for %s. See %s\n' "$1" "$work" >&2
    return 1
}

have_instance() {
    instance=$(hyprctl -j instances | jq -r '.[0].instance // empty')
    display=$(hyprctl -j instances | jq -r '.[0].wl_socket // empty')
    [[ -n $instance && -S $XDG_RUNTIME_DIR/$display ]]
}
until_ok have_instance
export HYPRLAND_INSTANCE_SIGNATURE=$instance WAYLAND_DISPLAY=$display

HOME="$work/home" "$caret" --model "$model" --learn "$work/state/words.db" --tab-center --trace >"$work/caret.log" 2>&1 &
pids+=("$!")
until_ok grep -q 'Configuration Loaded' "$work/caret.log"

"$browser" --user-data-dir="$work/profile" --disable-extensions --disable-background-networking --no-first-run --no-default-browser-check --ozone-platform=wayland --enable-wayland-ime --wayland-text-input-version=3 --remote-debugging-address=127.0.0.1 --remote-debugging-port=0 --app="file://$work/browser.html" >"$work/browser.log" 2>&1 &
pids+=("$!")

browser_eval() {
    node "$here/browser.mjs" "$work/profile" "$1"
}
browser_ready() { [[ $(browser_eval 'document.hasFocus() && document.activeElement.id === "message"') == true ]]; }
until_ok browser_ready

browser_expected() {
    [[ $(browser_eval '[document.activeElement.id, message.innerText.replaceAll("\u00a0", " ")]') == "[\"message\",\"$1\"]" ]]
}

# The browser evaluates real text in a contenteditable. All keys travel through
# the nested compositor rather than through DevTools' keyboard emulation.
wtype -d 70 teh
until_ok grep -q 'caret frame' "$work/caret.log"
wtype -k Tab
until_ok browser_expected 'the '
wtype -M ctrl -k z -m ctrl
until_ok browser_expected 'teh'
wtype -M ctrl -k a -m ctrl -k BackSpace -s 100 -d 65 teh
sleep .18
wtype -k Up -k Left -k Tab
until_ok browser_expected 'tehran '
wtype -M ctrl -k a -m ctrl -k BackSpace -s 100 -d 65 teh
sleep .18
wtype -M alt -k 3 -m alt
until_ok browser_expected 'tehuantepec '
wtype -M ctrl -k a -m ctrl -k BackSpace -s 100 -d 65 teh
until_ok browser_expected 'teh'
browser_eval 'second.focus()' >/dev/null
wtype -M alt -k 2 -m alt
[[ $(browser_eval '[document.activeElement.id, message.innerText, second.innerText]') == '["second","teh",""]' ]]
browser_eval 'message.focus()' >/dev/null
wtype -M ctrl -k a -m ctrl -k BackSpace -s 100 -d 65 ':smil'
sleep .18
wtype -k Tab
until_ok browser_expected '😊 '
printf 'Browser corrections, center emoji, shortcut navigation, and field-switch rejection passed\n'

wtype -M ctrl -k a -m ctrl -k BackSpace
wtype -d 60 'maza aa '
sleep .2
wtype -M alt -k 2 -m alt
until_ok browser_expected 'maza aa gaya '
wtype -M ctrl -k a -m ctrl -k BackSpace
wtype -d 60 ':indian_rupee'
sleep .15
wtype -M alt -k 2 -m alt
until_ok browser_expected '₹ '

printf 'https://example.org/documentation/a-long-title-with-more-text-and-a-section' | wl-copy --type text/plain
wtype -M ctrl -k a -m ctrl -k BackSpace
wtype -d 60 'https://example.org/doc'
sleep .2
wtype -M alt -k 2 -m alt
until_ok browser_expected 'https://example.org/documentation/a-long-title-with-more-text-and-a-section'

printf 'sundar monalisa dikhti' | wl-copy --type text/plain
wtype -M ctrl -k a -m ctrl -k BackSpace
wtype -d 60 'sundar monal'
sleep .2
wtype -M alt -k 2 -m alt
until_ok browser_expected 'sundar monalisa '

wtype -M ctrl -k a -m ctrl -k BackSpace
wtype -d 50 'demo@example.net '
until_ok browser_expected 'demo@example.net '
email_saved() {
    [[ $(sqlite3 "$work/state/words.db" "SELECT count(*) FROM learned WHERE previous = '@email' AND word = 'demo@example.net';") == 1 ]]
}
until_ok email_saved
browser_eval 'email.focus()' >/dev/null
wtype -d 70 'demo@'
sleep .2
wtype -M alt -k 2 -m alt
email_completed() { [[ $(browser_eval 'email.value') == '"demo@example.net"' ]]; }
until_ok email_completed

browser_eval 'message.focus()' >/dev/null
wtype -M ctrl -k a -m ctrl -k BackSpace
for _ in 1 2 3; do
    wtype -d 35 'mujhe chai chahiye '
done
wtype -M ctrl -k a -m ctrl -k BackSpace
wtype -d 60 ';mcc'
sleep .2
wtype -M alt -k 2 -m alt
until_ok browser_expected 'mujhe chai chahiye'

for draft in 'Dear Priya, please file zemreview ' 'arey yaar kya file zembuddy '; do
    for _ in 1 2; do
        wtype -M ctrl -k a -m ctrl -k BackSpace
        wtype -d 40 "$draft"
        until_ok browser_expected "$draft"
    done
done
tone_words_saved() {
    [[ $(sqlite3 "$work/state/words.db" "SELECT count(*) FROM learned WHERE count >= 2 AND ((previous = '@tone:formal:file' AND word = 'zemreview') OR (previous = '@tone:casual:file' AND word = 'zembuddy'));") == 2 ]]
}
until_ok tone_words_saved
for draft in 'Dear Priya, please file zemreview ' 'arey yaar kya file zembuddy '; do
    prefix=${draft%zem*}zem
    wtype -M ctrl -k a -m ctrl -k BackSpace
    wtype -d 40 "$prefix"
    sleep .2
    wtype -M alt -k 2 -m alt
    until_ok browser_expected "$draft"
done
printf 'Formal email and casual chat ranked different learned words for the same prefix\n'

for _ in 1 2; do
    wtype -M ctrl -k a -m ctrl -k BackSpace
    wtype -d 70 'kel'
    sleep .2
    wtype -d 70 'a '
    until_ok browser_expected 'kela '
done
choices_saved() {
    [[ $(sqlite3 "$work/state/words.db" "SELECT count FROM learned WHERE previous = '@choice:neutral::kel' AND word = 'kela';") == 2 ]]
}
until_ok choices_saved
wtype -M ctrl -k a -m ctrl -k BackSpace
wtype -d 70 'kel'
sleep .2
wtype -M alt -k 2 -m alt
until_ok browser_expected 'kela '
printf 'Two manually completed words promoted the preferred suggestion\n'

wtype -M ctrl -k a -m ctrl -k BackSpace
wtype -M alt -M shift -k p -m shift -m alt
wtype -d 65 'offtherecordword '
until_ok browser_expected 'offtherecordword '
[[ $(sqlite3 "$work/state/words.db" "SELECT count(*) FROM learned WHERE word = 'offtherecordword';") == 0 ]]
wtype -M alt -M shift -k p -m shift -m alt
wl-copy --clear
printf 'Hinglish, Unicode symbols, clipboard, email learning, and privacy passed\n'

browser_eval 'secret.focus()' >/dev/null
wtype -d 50 'demo@'
wtype -M alt -k 2 -m alt
[[ $(browser_eval 'secret.value') == '"demo@"' ]]
wtype -M ctrl -k a -m ctrl -k BackSpace
wtype -d 30 'protectedword '
[[ $(browser_eval 'document.activeElement.id === "secret" && secret.value === "protectedword "') == true ]]
[[ $(sqlite3 "$work/state/words.db" "SELECT count(*) FROM learned WHERE word = 'protectedword';") == 0 ]]

QT_QPA_PLATFORM=wayland QT_WAYLAND_TEXT_INPUT_PROTOCOL=zwp_text_input_v3 DOTY_CARET_NATIVE_STATE="$work/native.json" "$native" >"$work/native.log" 2>&1 &
pids+=("$!")
native_focus() {
    [[ $(hyprctl -i "$instance" -j activewindow | jq -r '.title') == "Doty caret native fixture" ]] &&
        jq -e '.focus == "entry"' "$work/native.json"
}
until_ok native_focus
wtype -d 75 teh
until_ok jq -e '.text == "teh"' "$work/native.json"
sleep .14
grim "$work/native.png"
rustc --edition=2024 "$here/popup.rs" -o "$work/find-popup"
popup_position=$("$work/find-popup" "$work/native.png")
read -r x y short_width <<<"$popup_position"
window_y=$(hyprctl -i "$instance" -j activewindow | jq -r '.at[1]')
caret_y=$(jq -r '.caretY' "$work/native.json")
((y < window_y + caret_y))
sample_popup() {
    magick "$1" -format "%[pixel:p{$x,$y}]" info:
}
opaque=$(sample_popup "$work/native.png")
sample_outline() {
    magick "$1" -format "%[pixel:p{$x,$((y - 12))}]" info:
}
outline=$(sample_outline "$work/native.png")
popup_pixel() {
    grim "$work/native-glass.png" && sample_popup "$work/native-glass.png"
}
became_translucent() {
    [[ $(popup_pixel) != "$opaque" ]] &&
        [[ $(sample_outline "$work/native-glass.png") == "$outline" ]]
}
became_opaque() { [[ $(popup_pixel) == "$opaque" ]]; }
printf 'true' >"$glass_state"
until_ok became_translucent
printf 'false' >"$glass_state"
until_ok became_opaque
printf 'Glass state updated the existing native popup without new typing\n'
hyprctl -i "$instance" dispatch "hl.dsp.cursor.move({x = $x, y = $y})" >/dev/null
wlrctl pointer click left
until_ok jq -e '.focus == "entry" and .text == "the "' "$work/native.json"
printf 'Native popup pixels and click without focus theft passed\n'

wtype -M ctrl -k a -m ctrl -k BackSpace -d 70 antidisest
until_ok jq -e '.text == "antidisest"' "$work/native.json"
sleep .2
grim "$work/native-long.png"
popup_position=$("$work/find-popup" "$work/native-long.png")
read -r x y long_width <<<"$popup_position"
((long_width > 216 && long_width > short_width + 64))
hyprctl -i "$instance" dispatch "hl.dsp.cursor.move({x = $x, y = $y})" >/dev/null
wlrctl pointer click left
until_ok jq -e '.focus == "entry" and .text == "antidisestablishmentarianism "' "$work/native.json"
printf 'Long recommendation expanded the popup and matched its click area\n'

wtype -d 65 'dotyword '
until_ok sqlite3 "$work/state/words.db" 'select 1;'
learned() {
    [[ $(sqlite3 "$work/state/words.db" "SELECT count FROM learned WHERE previous = 'antidisestablishmentarianism' AND word = 'dotyword';") == 1 ]]
}
until_ok learned
wtype -M ctrl -k a -m ctrl -k BackSpace -s 100 -d 70 'I would like to '
until_ok grep -q 'caret neural refinement' "$work/caret.log"
until_ok grep -q 'caret presented frame' "$work/caret.log"
printf 'Local learning, neural refinement, and presentation feedback passed\n'
