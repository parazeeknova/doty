-------------------------------
---- ENVIRONMENT VARIABLES ----
-------------------------------
-- See https://wiki.hypr.land/Configuring/Advanced-and-Cool/Environment-variables/
local cursor_theme = require("modules.cursor_theme")
hl.env("XCURSOR_SIZE", "28")
hl.env("XCURSOR_THEME", cursor_theme)
hl.env("HYPRCURSOR_SIZE", "28")
hl.env("HYPRCURSOR_THEME", cursor_theme)
hl.config({ cursor = { enable_hyprcursor = cursor_theme ~= "capitaine-cursors", sync_gsettings_theme = false } })

-- Toolkit Backend Variables
hl.env("GDK_BACKEND", "wayland,x11,*")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("SDL_VIDEODRIVER", "wayland")
hl.env("CLUTTER_BACKEND", "wayland")

-- XDG Specifications
hl.env("XDG_CURRENT_DESKTOP", "Hyprland")
hl.env("XDG_SESSION_TYPE", "wayland")
hl.env("XDG_SESSION_DESKTOP", "Hyprland")

-- Qt Variables
hl.env("QT_AUTO_SCREEN_SCALE_FACTOR", "1")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")
hl.env("QT_QPA_PLATFORMTHEME", "qt5ct")

-- CUA / Hermes Wayland Driver
hl.env("CUA_DRIVER_RS_ENABLE_WAYLAND", "1")
hl.env("HERMES_CUA_DRIVER_CMD", "/run/current-system/sw/bin/cua-driver")
