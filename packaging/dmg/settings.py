# dmgbuild settings for the installer window. Used by scripts/make-dmg.sh, which passes
# -D app=<path to Snag.app> and -D root=<repository root>.
#
# The background is packaging/dmg/background.png (+ @2x), drawn in code:
#   "$(swift build --show-bin-path)/Snag" --dmg-background-render packaging/dmg/background.png
# Its layout (Sources/Snag/DMGBackground.swift) must match the window and icon places here.
import os

root = defines["root"]
app = defines["app"]
name = os.path.basename(app)

files = [app]
symlinks = {"Applications": "/Applications"}
# The mounted volume's icon: the app's own.
icon = os.path.join(app, "Contents/Resources/Snag.icns")
background = os.path.join(root, "packaging/dmg/background.png")

format = "UDZO"
filesystem = "HFS+"

# A plain icon window, no toolbar, sidebar or status bar. The background is 660 x 440 points; the
# window shows the top 660 x 400 (window_rect includes the title bar).
window_rect = ((200, 120), (660, 432))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

icon_size = 128
text_size = 13
label_pos = "bottom"
arrange_by = None
# Centres of the two icons, either side of him (DMGBackgroundView.appIcon / .applications).
icon_locations = {name: (165, 190), "Applications": (495, 190)}
