"""Set the mounted installer volume's Finder icon-view layout."""

from pathlib import Path
import sys

from ds_store import DSStore
from mac_alias import Alias


volume = Path(sys.argv[1])
background = volume / ".background.tiff"

with DSStore.open(str(volume / ".DS_Store"), "w+") as store:
    store["."]["vSrn"] = ("long", 1)
    store["."]["icvl"] = ("type", b"icnv")
    store["."]["bwsp"] = {
        "WindowBounds": "{{140, 120}, {720, 420}}",
        "ShowStatusBar": False,
        "ShowToolbar": False,
        "ShowTabView": False,
        "ShowSidebar": False,
        "ShowPathbar": False,
        "ContainerShowSidebar": False,
    }
    store["."]["icvp"] = {
        "viewOptionsVersion": 1,
        "backgroundType": 2,
        "backgroundImageAlias": Alias.for_file(str(background)).to_bytes(),
        "arrangeBy": "none",
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
        "showIconPreview": True,
        "showItemInfo": False,
        "labelOnBottom": True,
        "textSize": 13.0,
        "iconSize": 96.0,
    }
    store["PVEView.app"]["Iloc"] = (186, 216)
    store["Applications"]["Iloc"] = (534, 216)
