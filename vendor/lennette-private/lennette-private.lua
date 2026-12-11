-- Requires the private_overlay patch for Hyprland 11cbc6c577b84ffb1edf4df3fc5b6128c3ae6947.
-- Load after Lennette's generated shortcut module. An unpatched compositor must
-- reject this rule: a normal float/pin rule does not provide capture exclusion.
hl.window_rule({
	name = "lennette-private-overlay",
	match = { class = [[^(com\.itssingularity\.lennette|dev\.lennette\.overlay|lennette)$]] },
	float = true,
	pin = true,
	border_size = 0,
	rounding = 0,
	private_overlay = true,
	no_blur = true,
	no_shadow = true,
})
hl.window_rule({
	name = "lennette-overlay-size",
	match = { class = [[^com\.itssingularity\.lennette$]], title = "^Lennette$" },
	size = { 720, 620 },
	center = true,
})
hl.window_rule({
	name = "lennette-dashboard-size",
	match = { class = [[^com\.itssingularity\.lennette$]], title = "^Lennette Dashboard$" },
	size = { 1100, 760 },
	center = true,
})
