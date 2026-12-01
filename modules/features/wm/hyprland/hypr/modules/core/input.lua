---------------
---- INPUT ----
---------------
hl.config({
	input = {
		kb_layout = "us",
		kb_variant = "",
		kb_model = "",
		kb_options = "",
		kb_rules = "",

		follow_mouse = 1,

		sensitivity = 0,

		touchpad = {
			natural_scroll = true,
		},
	},
	cursor = {
		no_warps = true,
	},
})

hl.gesture({
	fingers = 4,
	direction = "horizontal",
	action = "workspace",
})

hl.gesture({
	fingers = 4,
	direction = "up",
	action = function()
		-- Close scrolloverview before toggling hymission to keep them exclusive.
		if hl.plugin.scrolloverview then
			hl.plugin.scrolloverview.overview("close")
		end
		if hl.plugin.hymission then
			hl.plugin.hymission.toggle()
		end
		-- Sync bar visibility once the overview transition settles.
		hl.exec_cmd("sh -c 'sleep 0.35; hyprctl layoutmode syncoverview >/dev/null 2>&1'")
	end,
})
