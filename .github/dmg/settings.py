# The DMG's window for dmgbuild (.github/workflows/release.yml): TilingBud on the left, the Applications link on the right of the
# background's arrow, opened by itself when the image is mounted. dmgbuild runs this file without `__file__`, so the
# app and this folder come in as `-D app=<path> -D here=<folder>`.
import os.path

app = defines["app"]  # noqa: F821 (dmgbuild passes `defines`)
here = defines["here"]  # noqa: F821

format = "UDZO"
files = [app]
symlinks = {"Applications": "/Applications"}
background = os.path.join(here, "background.png")  # background@2x.png beside it is taken for Retina
window_rect = ((200, 160), (660, 420))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 112
text_size = 13
icon_locations = {
    os.path.basename(app): (165, 190),
    "Applications": (495, 190),
}
hide_extensions = [os.path.basename(app)]
