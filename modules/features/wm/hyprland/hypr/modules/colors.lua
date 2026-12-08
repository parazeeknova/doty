local cache_home = os.getenv("XDG_CACHE_HOME")
if not cache_home or cache_home == "" then
	cache_home = (os.getenv("HOME") or "") .. "/.cache"
end

local ok, cached = pcall(dofile, cache_home .. "/apos/theme/hypr/colors.lua")
if ok and type(cached) == "table" then
	return cached
end

return {
	active_border = "rgba(d9c76fee)",
	inactive_border = "rgba(4a4739aa)",
	border_color = "rgb(d9c76f)",
	accent_hex = "d9c76f",
	bg_hex = "15130c",
	bg_dark_hex = "222017",
	bg_light_hex = "4a4739",
	fg_hex = "e8e2d4",
	fg_light_hex = "cdc6b4",
	secondary_hex = "d0c7a2",
	tertiary_hex = "a8d0b4",
	error_hex = "ffb4ab",
}
