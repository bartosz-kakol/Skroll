# dmgbuild settings for Skroll's disk image. scripts/release.sh passes the app
# and the background with `-D app=<path> -D background=<path>`; see
# "Releasing" in CLAUDE.md.
#
# The window size and icon positions must match the drawing in
# scripts/dmg-background.swift.

import os.path

app = defines["app"]  # pyright: ignore  (dmgbuild provides `defines`)

format = "ULMO"
filesystem = "HFS+"

files = [app]
symlinks = {"Applications": "/Applications"}
hide_extensions = [os.path.basename(app)]

icon = os.path.join(app, "Contents", "Resources", "AppIcon.icns")
background = defines["background"]  # pyright: ignore

default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
# The height includes Finder's 32 pt title bar, so the content is 640×360.
window_rect = ((200, 200), (640, 392))

icon_size = 128
text_size = 13
label_pos = "bottom"
arrange_by = None
icon_locations = {
    os.path.basename(app): (180, 200),
    "Applications": (460, 200),
}
