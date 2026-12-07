def color:
  if type == "string" and test("^#[0-9A-Fa-f]{6}$") then .
  else error("Invalid Apostrophe palette color")
  end;

{
  name: "Apostrophe",
  background: (.bg | color),
  surface: (.bg_dark | color),
  text: (.fg | color),
  accent: (.accent | color),
  danger: (.error | color),
  muted: (.bg_dark | color),
  highlight: (.bg_light | color),
  border: (.bg_light | color),
  dim_text: (.fg_light | color)
}
| to_entries[]
| "\(.key) = \(.value | tojson)"
