# dmgbuild settings for Pillowcast's disk image: the app on the left, an Applications shortcut
# on the right, and a background with an arrow between them, so installing is one drag.
# make-dmg.sh passes the app's path as -D app=... ; the layout matches scripts/dmg-background.py.
import os

app = defines["app"]  # noqa: F821 (dmgbuild provides `defines`)
here = os.path.dirname(os.path.abspath(__file__))

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(here, "..", "Resources", "AppIcon.icns")
background = os.path.join(here, "..", "Resources", "dmg", "background.png")  # background@2x.png is picked up too

window_rect = ((200, 160), (640, 340))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
include_icon_view_settings = True
icon_size = 128
text_size = 13
arrange_by = None
icon_locations = {
    os.path.basename(app): (170, 190),
    "Applications": (470, 190),
}
hide_extensions = [os.path.basename(app)]
