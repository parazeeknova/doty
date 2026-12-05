"""Locate the fixture's accent outline in a real compositor screenshot."""

import subprocess
import sys

image = sys.argv[1]
width, height = map(
    int, subprocess.check_output(["magick", image, "-format", "%w %h", "info:"]).split()
)
pixels = subprocess.check_output(["magick", image, "-depth", "8", "rgb:-"])
accent = bytes.fromhex("ff00ff")
for y in range(height):
    line = pixels[y * width * 3 : (y + 1) * width * 3]
    points = [x for x in range(width) if line[x * 3 : x * 3 + 3] == accent]
    if len(points) > 180 and 280 <= points[-1] - points[0] <= 300:
        print((points[0] + points[-1]) // 2, y + 14)
        sys.exit(0)
sys.exit("Did not find the caret popup accent border")
