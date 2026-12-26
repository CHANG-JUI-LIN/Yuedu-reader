# dmgbuild settings: the window the disk image opens, with the app on the left and the
# Applications folder it is dragged to on the right. `app` is given by scripts/mac_dmg.sh.
import os.path

app = defines["app"]  # noqa: F821 — dmgbuild runs this file with `defines` in scope
name = os.path.basename(app)

format = "ULFO"
filesystem = "HFS+"
# The mounted image's own icon: the app's, which Xcode draws from AppIcon.icon.
icon = os.path.join(app, "Contents/Resources/AppIcon.icns")
files = [app]
symlinks = {"Applications": "/Applications"}
hide_extensions = [name]
# An arrow between the two; dmgbuild takes background@2x.png along with it.
background = "scripts/mac_dmg/background.png"
window_rect = ((200, 200), (640, 280))
icon_size = 128
text_size = 13
icon_locations = {name: (140, 120), "Applications": (500, 120)}
