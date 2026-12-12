# dmgbuild settings for the installer window. Usage: dmgbuild -s Resources/dmg-settings.py -D app=<path> -D background=Resources/dmg-background.tiff "RipRenamer" out.dmg
import os

app = defines["app"]  # noqa: F821 (provided by dmgbuild)
appname = os.path.basename(app)

format = "UDZO"
files = [app]
symlinks = {"Applications": "/Applications"}
background = defines["background"]  # noqa: F821
window_rect = ((200, 200), (640, 400))
icon_size = 128
text_size = 13
icon_locations = {appname: (160, 190), "Applications": (480, 190)}
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
default_view = "icon-view"
