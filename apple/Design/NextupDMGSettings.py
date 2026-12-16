import atexit
import os
import struct
import tempfile
import zlib

format = "UDZO"
files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
window_rect = ((160, 150), (560, 320))
default_view = "icon-view"
arrange_by = None
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 88
text_size = 14
icon_locations = {"Nextup.app": (145, 120), "Applications": (415, 120)}

# The background and Finder icon positions share the same top-left origin.
# Draw a slim, round-ended black arrow with supersampled edges.
def _arrow_background(path):
    width, height = window_rect[1]
    center_x = (icon_locations["Nextup.app"][0] + icon_locations["Applications"][0]) / 2
    center_y = icon_locations["Nextup.app"][1]
    points = ((-28, 0, 28, 0), (17, -10, 28, 0), (17, 10, 28, 0))
    image = bytearray(b"\xff" * (width * height))

    def near_stroke(x, y, x1, y1, x2, y2):
        dx, dy = x2 - x1, y2 - y1
        t = min(1, max(0, ((x - x1) * dx + (y - y1) * dy) / (dx * dx + dy * dy)))
        return (x - (x1 + t * dx)) ** 2 + (y - (y1 + t * dy)) ** 2 <= 1.125 ** 2

    for y in range(int(center_y) - 13, int(center_y) + 14):
        for x in range(int(center_x) - 31, int(center_x) + 32):
            covered = sum(
                any(near_stroke(x + sx - center_x, y + sy - center_y, *line) for line in points)
                for sx in (0.125, 0.375, 0.625, 0.875)
                for sy in (0.125, 0.375, 0.625, 0.875)
            )
            image[y * width + x] = round(255 * (1 - covered / 16))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    rows = b"".join(b"\0" + image[y * width:(y + 1) * width] for y in range(height))
    with open(path, "wb") as file:
        file.write(b"\x89PNG\r\n\x1a\n")
        file.write(chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0)))
        file.write(chunk(b"IDAT", zlib.compress(rows)))
        file.write(chunk(b"IEND", b""))

_background_dir = tempfile.TemporaryDirectory(prefix="nextup-dmg-art-")
atexit.register(_background_dir.cleanup)
background = os.path.join(_background_dir.name, "Install.png")
_arrow_background(background)
