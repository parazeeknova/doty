def color:
  if type == "string" and test("^#[0-9A-Fa-f]{6}$") then .
  else error("Invalid Apostrophe palette color")
  end;

{
  mode: (if .is_light == "true" then "light" else "dark" end),
  background: (.bg | color),
  dark_background: (.bg_dark | color),
  lighter_background: (.bg_light | color),
  foreground: (.fg | color),
  dark_foreground: (.fg_light | color),
  muted: (.fg_light | color),
  accent: (.accent | color),
  selection: (.bg_light | color),
  red: (.error | color),
  green: (.secondary | color),
  yellow: (.tertiary | color),
  blue: (.accent | color)
}
| to_entries[]
| "\(.key) = \(.value | tojson)"
