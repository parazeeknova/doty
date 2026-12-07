local config_dir = os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")
local file = io.open(config_dir .. "/apos/cursor-theme", "r")
local theme = file and file:read("*l")
if file then
	file:close()
end

if theme == "Hornet" or theme == "Jeanne-Darc-Alter" or theme == "Kurumi-Tokisaki" then
	return theme
end
return "capitaine-cursors"
