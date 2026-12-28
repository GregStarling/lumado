# Loaded by dmgbuild with -D root=/absolute/stage/directory.
from pathlib import Path

root = Path(defines["root"])
app = root / "Lumado.app"
format = "UDZO"
files = [str(app), str(root / "Lumado Guide")]
symlinks = {"Applications": "/Applications"}
background = str(root / "Install.png")
icon = str(app / "Contents" / "Resources" / "Lumado.icns")
window_rect = ((180, 110), (640, 448))
icon_size = 92
text_size = 13
icon_locations = {"Lumado.app": (146, 174), "Applications": (494, 174), "Lumado Guide": (124, 354)}
show_icon_preview = False
